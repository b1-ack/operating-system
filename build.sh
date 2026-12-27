#!/usr/bin/bash
set -e

PROFILE=
CLEAR=0
VERBOSE=()
LOCATION=
PREPARE=0
ARGS=("$@")
while (($#)); do
  ARG=$1
  shift
  case "$ARG" in
    --help|-h)
      cat <<'HELP'
Usage: ./build.sh [--amd64 | --arm64 | --i386 | --cinnamon | --plasma] [-l DIR] [-p | -c] [--verbose]

Choose one build profile or omit it to open the menu.

  --amd64     Build for amd64
  --arm64     Build for arm64
  --i386      Build for i386
  --cinnamon  Build Cinnamon for amd64
  --plasma    Build Plasma for amd64
  --verbose   Show detailed live-build output
  -l, --location DIR  Build directly in a new or empty DIR (default: temporary directory in /var/tmp)
  -p, --prepare       Keep the prepared configuration without building the ISO
  -c, --clear Remove the build directory even on failure or Ctrl+C, without asking
  -h, --help  Show this help and exit

Example: ./build.sh --amd64 --verbose
HELP
      exit 0
      ;;
    --amd64|--arm64|--i386|--cinnamon|--plasma)
      if [ -n "$PROFILE" ]; then
        echo "Specify only one build profile: --amd64, --arm64, --i386, --cinnamon or --plasma" >&2
        exit 1
      fi
      PROFILE=${ARG#--}
      ;;
    -l|--location)
      if [[ -z ${1:-} || $1 == -* ]]; then
        echo "$ARG requires a directory" >&2
        exit 1
      fi
      LOCATION=$1
      shift
      ;;
    -p|--prepare) PREPARE=1 ;;
    --verbose) VERBOSE=(--verbose) ;;
    --clear|-c) CLEAR=1 ;;
    *) echo "Unknown option: $ARG" >&2; exit 1 ;;
  esac
done

if (( PREPARE && CLEAR )); then
  echo "Cannot use --prepare (-p) and --clear (-c) together." >&2
  exit 1
fi

SCRIPT_PATH=$(readlink -f -- "${BASH_SOURCE[0]}")
if [ "$EUID" -ne 0 ]; then
  exec sudo bash "$SCRIPT_PATH" "${ARGS[@]}"
fi

as_user() {
  runuser -u "${SUDO_USER:-root}" -- "$@"
}

remove_build() {
  trap '' INT
  cd /
  local mountpoint
  while read -r _ _ _ _ mountpoint _; do
    printf -v mountpoint '%b' "$mountpoint"
    if [[ $mountpoint == "$BUILD" || $mountpoint == "$BUILD/"* ]]; then
      echo "Still mounted, keeping $BUILD" >&2
      return 1
    fi
  done < /proc/self/mountinfo
  if [ -n "$LOCATION" ]; then
    find "$BUILD" -xdev -mindepth 1 -delete
  else
    rm -rf --one-file-system -- "$BUILD"
  fi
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

if [ -z "$PROFILE" ]; then
  echo "1) amd64"
  echo "2) arm64"
  echo "3) i386"
  echo "4) Cinnamon"
  echo "5) Plasma"
  echo "0) Exit"
  read -rp "Select build profile [0-5]: " N

  case "$N" in
    1) PROFILE=amd64 ;;
    2) PROFILE=arm64 ;;
    3) PROFILE=i386 ;;
    4) PROFILE=cinnamon ;;
    5) PROFILE=plasma ;;
    0) exit 0 ;;
    *) echo "Invalid build profile"; exit 1 ;;
  esac
fi

if ! which git lb &>/dev/null; then
  echo "Installing git and live-build..."
  apt install -y git live-build
fi

ISO_PROFILE=$PROFILE
case "$PROFILE" in
  cinnamon|plasma) ISO_PROFILE="${PROFILE^}-amd64" ;;
esac
OUTPUT="$PWD/B1ackOS-$(date +%Y.%m.%d)-${ISO_PROFILE}.iso"
if [ -n "$LOCATION" ]; then
  as_user mkdir -p -- "$LOCATION"
  BUILD=$(as_user realpath -e -- "$LOCATION")
  if [[ $BUILD == *'"'* || $BUILD == *$'\n'* ]]; then
    echo "Build location cannot contain double quotes or newlines" >&2
    exit 1
  fi
  CONTENTS=$(as_user find "$BUILD" -mindepth 1 -maxdepth 1 -printf x -quit)
  if [ -n "$CONTENTS" ]; then
    echo "Build directory must be empty: $BUILD" >&2
    exit 1
  fi
  as_user mkdir "$BUILD/source"
else
  BUILD=$(as_user mktemp -d "/var/tmp/B1ackOS-$PROFILE.XXXXXX")
fi
cd "$(dirname -- "$SCRIPT_PATH")"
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
  case "$1" in
    cinnamon)
      cp -a amd64/. "$2/source"
      cp -a cinnamon/. "$2/source/config/"
      ;;
    plasma)
      cp -a amd64/config "$2/amd64-config"
      cp -a plasma/. "$2/source"
      ;;
    *) cp -a "$1/." "$2/source" ;;
  esac
' bash "$PROFILE" "$BUILD"

cd "$BUILD"
SRC="$BUILD/source"
case "$PROFILE" in
  cinnamon|plasma) ARCH=amd64 ;;
  *) ARCH=$PROFILE ;;
esac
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
if [ "$PROFILE" = plasma ]; then
  as_user cp -a "$BUILD/amd64-config/." config/
fi
as_user cp -a "$SRC/config/." config/
as_user rm -rf -- apt.conf sources.list lists empty source amd64-config
as_user sed -i "s/@KERNEL@/$KERNEL/g" config/includes.binary/boot/grub/config.cfg
if [ "$PROFILE" = plasma ]; then
  as_user sed -i "s/@KERNEL@/$KERNEL/g" config/includes.binary/boot/grub/live-theme/theme.txt
fi
if [ "$PREPARE" = 1 ]; then
  trap - EXIT INT
  echo "Configuration ready: $BUILD/config"
  exit 0
fi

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
