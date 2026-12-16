#!/usr/bin/bash
set -e

ARCH=
CLEAR=0
VERBOSE=()
for ARG in "$@"; do
  case "$ARG" in
    --help|-h)
      cat <<'HELP'
Usage: ./build.sh [--amd64 | --arm64 | --i386] [--verbose] [--clear]

Choose one architecture or omit it to open the menu.

  --amd64     Build for amd64
  --arm64     Build for arm64
  --i386      Build for i386
  --verbose   Show detailed live-build output
  -c, --clear Remove the build directory even on failure or Ctrl+C, without asking
  -h, --help  Show this help and exit

Example: ./build.sh --amd64 --verbose
HELP
      exit 0
      ;;
    --amd64|--arm64|--i386)
      if [ -n "$ARCH" ]; then
        echo "Specify only one architecture: --amd64, --arm64 or --i386" >&2
        exit 1
      fi
      ARCH=${ARG#--}
      ;;
    --verbose) VERBOSE=(--verbose) ;;
    --clear|-c) CLEAR=1 ;;
    *) echo "Unknown option: $ARG" >&2; exit 1 ;;
  esac
done

SCRIPT_PATH=$(readlink -f -- "${BASH_SOURCE[0]}")
if [ "$EUID" -ne 0 ]; then
  exec sudo bash "$SCRIPT_PATH" "$@"
fi

as_user() {
  runuser -u "${SUDO_USER:-root}" -- "$@"
}

remove_build() {
  trap '' INT
  cd /
  if grep -qE "^[^ ]+ [^ ]+ [^ ]+ [^ ]+ $BUILD(/| )" /proc/self/mountinfo; then
    echo "Still mounted, keeping $BUILD" >&2
    return 1
  fi
  rm -rf --one-file-system -- "$BUILD"
}

interrupted() {
  trap '' INT
  echo
  echo "Build stopped."
  while read -rp "Delete $BUILD? [Y/n] " ANSWER; do
    case "$ANSWER" in
      [Yy]|"") remove_build; exit 130 ;;
      [Nn]) break ;;
    esac
  done
  echo "Keeping $BUILD"
  exit 130
}

if [ -z "$ARCH" ]; then
  echo "1) amd64"
  echo "2) arm64"
  echo "3) i386"
  echo "0) Exit"
  read -rp "Select architecture [0-3]: " N

  case "$N" in
    1) ARCH=amd64 ;;
    2) ARCH=arm64 ;;
    3) ARCH=i386 ;;
    0) exit 0 ;;
    *) echo "Invalid architecture"; exit 1 ;;
  esac
fi

if ! which git lb &>/dev/null; then
  echo "Installing git and live-build..."
  apt install -y git live-build
fi

OUTPUT="$PWD/B1ackOS-$(date +%Y.%m.%d)-$ARCH.iso"
cd "$(dirname -- "$SCRIPT_PATH")"
BUILD=$(as_user mktemp -d "/var/tmp/B1ackOS-$ARCH.XXXXXX")
if [ "$CLEAR" = 1 ]; then
  trap remove_build EXIT
  trap 'exit 130' INT
else
  trap interrupted INT
fi
echo "Build directory: $BUILD"

as_user bash -ec '
  LOCK=$(git rev-parse --git-path b1ack-build.lock)
  exec 9>>"$LOCK"
  if flock -n 9; then
    : > "$LOCK"
    git pull --ff-only
    echo ready > "$LOCK"
    flock -s 9
  else
    echo "Waiting for the shared Git update..."
    flock -s 9
  fi

  if ! grep -qx ready "$LOCK"; then
    echo "Git update failed" >&2
    exit 1
  fi
  cp -a "$1" "$2/source"
' bash "$ARCH" "$BUILD"

cd "$BUILD"
SRC="$BUILD/source"
SUITE=sid
FLAVOUR=$ARCH
if [ "$ARCH" = i386 ]; then
  SUITE=bookworm
  FLAVOUR=686-pae
fi

echo "Checking Debian $SUITE for linux-image-$FLAVOUR..."
as_user mkdir lists empty
echo "deb https://deb.debian.org/debian $SUITE main" > sources.list
if [ "$SUITE" = bookworm ]; then
  echo "deb https://deb.debian.org/debian-security bookworm-security main" >> sources.list
fi

cat > apt.conf <<EOF
Dir::Etc::parts "$BUILD/empty";
Dir::Etc::main "-";
Dir::Etc::sourcelist "$BUILD/sources.list";
Dir::Etc::sourceparts "-";
Dir::State::lists "$BUILD/lists";
Dir::State::status "/dev/null";
Dir::Cache::pkgcache "";
Dir::Cache::srcpkgcache "";
APT::Architecture "$ARCH";
APT::Architectures { "$ARCH"; };
Acquire::Languages "none";
EOF
as_user env APT_CONFIG="$BUILD/apt.conf" apt-get update --error-on=any
KERNEL=$(as_user env LC_ALL=C APT_CONFIG="$BUILD/apt.conf" apt-cache depends "linux-image-$FLAVOUR" |
  sed -n 's/^ *Depends: linux-image-\([0-9][a-z0-9.+~-]*\)$/\1/p')
if [[ ! $KERNEL =~ ^[0-9][a-z0-9.+~-]*-$FLAVOUR$ ]]; then
  echo "Could not determine the Debian kernel for $ARCH" >&2
  exit 1
fi
echo "Live kernel: $KERNEL"

as_user bash "$SRC/lb.sh"
as_user cp -a "$SRC/config" .
as_user sed -i "s/@KERNEL@/$KERNEL/g" config/includes.binary/boot/grub/config.cfg
unshare --mount --propagation private lb build "${VERBOSE[@]}"

if [ ! -s "binary/live/vmlinuz-$KERNEL" ] || [ ! -s "binary/live/initrd.img-$KERNEL" ]; then
  echo "Live kernel or initrd does not match GRUB: $KERNEL" >&2
  exit 1
fi

ISO=(*.iso)
if [ "${#ISO[@]}" != 1 ] || [ ! -s "$ISO" ]; then
  echo "Expected one non-empty ISO in $PWD" >&2
  exit 1
fi

chown -h "${SUDO_UID:-0}:${SUDO_GID:-0}" -- "$ISO"
as_user mv -nT -- "$ISO" "$OUTPUT"
if [ -e "$ISO" ]; then
  echo "File already exists: $OUTPUT" >&2
  exit 1
fi

trap - EXIT
remove_build
printf '\033[32mISO saved to \033[97m"%s"\033[0m\n' "$OUTPUT"
SHA256=$(sha256sum < "$OUTPUT")
printf '\033[32mSHA256: \033[97m%s\033[0m\n' "${SHA256%% *}"


#      |\      _,,,---,,_
#      /,`.-'`'    -.  ;-;;,_
#     |,4-  ) )-,_. ,\ (  `'-'
#    '---''(_/--'  `-'\_)
