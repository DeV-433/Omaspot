#!/usr/bin/env bash
# Run without a network connection, a live hotspot or access to user settings.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME=$tmp PATH="$tmp:$PATH"
cat > "$tmp/nmcli" <<'MOCK'
#!/bin/bash
echo 'wlan0:wifi:connected:Omaspot hotspot'
MOCK
cat > "$tmp/iw" <<'MOCK'
#!/bin/bash
case "$*" in
  "dev wlan0 info")
    echo info >> "$HOME/calls"
    printf 'type AP\nchannel 6 (2437 MHz)\n' ;;
  "dev wlan0 station dump")
    case "$SCAN" in
      failed) exit 1 ;;
      joined) echo 'Station AA:BB:CC:DD:EE:FF (on wlan0)' ;;
    esac ;;
  *) exit 1 ;;
esac
MOCK
printf '#!/bin/bash\nexit 0\n' > "$tmp/ip"
chmod +x "$tmp"/{nmcli,iw,ip}

[[ $(backend/omaspotctl status) == $'active\twlan0\t0\t\t\t6\t2437' ]]
[[ $(cat "$tmp/calls") == info ]]
[[ $(SCAN=empty backend/omaspotctl clients --snapshot) == stations=0 ]]
if SCAN=failed backend/omaspotctl clients --snapshot > "$tmp/out"; then exit 1; fi
[[ ! -s $tmp/out ]]
row=$'aa:bb:cc:dd:ee:ff\t*\t*\tconnected'
[[ $(SCAN=joined backend/omaspotctl clients --snapshot) == $'stations=1\n'"$row" ]]
[[ $(SCAN=joined backend/omaspotctl clients) == "$row" ]]
