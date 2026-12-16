#!/usr/bin/env bash
set -e
CREATOR="B1ackOS <support@b1ack.net>"
TRACKERS=(-a udp://tracker.opentrackr.org:1337/announce -a udp://open.tracker.cl:1337/announce -a udp://tracker.torrent.eu.org:451/announce)

for p in mktorrent python3 python3-pip; do
  dpkg -s $p &>/dev/null || { echo "Please install $p: sudo apt install $p"; exit 1; }
done

pip3 install --user --break-system-packages torf

read -rp "ISO URL: " URL
read -erp "ISO path: " F
if [[ ! -f "$F" ]]; then
  case "$F" in
    \'*\'|\"*\") F="${F:1:-1}" ;;
  esac
fi
F="${F/#\~/$HOME}"
if [[ ! -f "$F" || ! -r "$F" ]]; then
  printf 'ISO file missing or unreadable: %s\n' "$F" >&2
  exit 1
fi
N=$(basename "${F%.iso}")
T="$N.torrent"

mktorrent "${TRACKERS[@]}" -c "$N" -w "$URL" -o "$T" "$F"
python3 -c 'import sys;from torf import Torrent;t=Torrent.read(sys.argv[1]);t.created_by=sys.argv[2];t.write(sys.argv[1],overwrite=True)' "$T" "$CREATOR"
