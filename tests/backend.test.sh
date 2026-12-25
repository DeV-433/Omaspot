#!/usr/bin/env bash
# Run without a network connection, a live hotspot or access to user settings.
set -euo pipefail
trap 'echo "Test failed at ${BASH_SOURCE[0]}:$LINENO" >&2' ERR
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME=$tmp PATH="$tmp:$PATH"
mkdir -p "$HOME/.local/state/omarchy/settings/omaspot"
echo 11111111-1111-4111-8111-111111111111 > "$HOME/.local/state/omarchy/settings/omaspot/profile-uuid"
cat > "$tmp/nmcli" <<'MOCK'
#!/bin/bash
echo query >> "$HOME/queries"
echo "wlan0:wifi:${AP_STATE_MOCK:-connected}:11111111-1111-4111-8111-111111111111"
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
      garbage) echo 'unexpected output' ;;
      invalid) echo 'Station malformed' ;;
      joined) echo 'Station AA:BB:CC:DD:EE:FF (on wlan0)' ;;
    esac ;;
  *) exit 1 ;;
esac
MOCK
printf '#!/bin/bash\nexit 0\n' > "$tmp/ip"
chmod +x "$tmp"/{nmcli,iw,ip}

[[ $(backend/omaspotctl status) == $'active\twlan0\t0\t\t\t6\t2437' ]]
for state in 'connecting (configuring)' 'disconnecting'; do
  [[ $(AP_STATE_MOCK="$state" backend/omaspotctl status --brief) == pending ]]
  [[ -z $(AP_STATE_MOCK="$state" backend/omaspotctl clients --snapshot) ]]
done
for scan in invalid garbage; do
  if SCAN="$scan" backend/omaspotctl clients --snapshot >"$tmp/out"; then exit 1; fi
  [[ ! -s $tmp/out ]]
done
[[ $(cat "$tmp/calls") == info ]]
[[ $(SCAN=empty backend/omaspotctl clients --snapshot) == stations=0 ]]
if SCAN=failed backend/omaspotctl clients --snapshot > "$tmp/out"; then exit 1; fi
[[ ! -s $tmp/out ]]
row=$'aa:bb:cc:dd:ee:ff\t*\t*\tconnected'
[[ $(SCAN=joined backend/omaspotctl clients --snapshot) == $'stations=1\n'"$row" ]]
[[ $(SCAN=joined backend/omaspotctl clients) == "$row" ]]

# Closed-panel scans preserve idle safety without querying names or addresses.
cat > "$tmp/ip" <<'MOCK'
#!/bin/bash
echo ip >> "$HOME/calls"
case "$*" in
  *neigh*) echo '10.42.0.9 lladdr aa:bb:cc:dd:ee:ff REACHABLE' ;;
  "-4 -o addr"*) echo '2: wlan0 inet 10.42.0.1/24 scope global wlan0' ;;
esac
MOCK
cat > "$tmp/dig" <<'MOCK'
#!/bin/bash
echo dig >> "$HOME/calls"
printf 'phone.\nsecond-answer.\n'
MOCK
chmod +x "$tmp/dig"
[[ $(SCAN=joined backend/omaspotctl clients --brief) == $'stations=1\n'"$row" ]]
[[ $(SCAN=empty backend/omaspotctl clients --brief) == stations=0 ]]
if SCAN=failed backend/omaspotctl clients --brief > "$tmp/out"; then exit 1; fi
[[ ! -s $tmp/out && $(cat "$tmp/calls") == info ]]
[[ $(SCAN=joined backend/omaspotctl clients --snapshot) == $'stations=1\naa:bb:cc:dd:ee:ff\t10.42.0.9\tphone\tconnected' ]]
[[ $(cat "$tmp/calls") == $'info\nip\nip\ndig' ]]

# Combined polls use a single NM query and never turn a failed scan into zero.
: >"$tmp/queries"
active=$'active\twlan0\t0\t\t\t6\t2437'
[[ $(SCAN=joined backend/omaspotctl status --brief) == "$active"$'\nstations=1\n'"$row" ]]
[[ $(cat "$tmp/queries") == query ]]
if SCAN=failed backend/omaspotctl status --brief >"$tmp/out"; then exit 1; fi
[[ $(cat "$tmp/out") == "$active" ]]
[[ $(SCAN=empty backend/omaspotctl status --snapshot) == "$active"$'\nstations=0' ]]

# The current MAC/IP pair is authoritative, even with cached DNS results.
: >"$tmp/calls"
cached=$'stations=1\naa:bb:cc:dd:ee:ff\t10.42.0.9\tcached\tconnected\n'
[[ $(OMASPOT_CLIENT_CACHE="$cached" SCAN=joined backend/omaspotctl status --snapshot) == "$active"$'\n'"${cached%$'\n'}" ]]
[[ $(cat "$tmp/calls") == $'info\nip' ]]
for stale in "${cached/0.9/0.8}" "${cached/aa:bb/ff:bb}" "${cached/cached/<invalid>}"; do
  [[ $(OMASPOT_CLIENT_CACHE="$stale" SCAN=joined backend/omaspotctl status --snapshot) == *$'\tphone\tconnected' ]]
done
[[ $(grep -c '^dig$' "$tmp/calls") == 3 ]]
[[ $(OMASPOT_CLIENT_CACHE="$cached" SCAN=empty backend/omaspotctl status --snapshot) == "$active"$'\nstations=0' ]]

# Service failures must not look like a clean stop or a missing adapter.
printf '#!/bin/bash\nexit 8\n' > "$tmp/nmcli"
[[ $(backend/omaspotctl status || true) == unknown ]]
if backend/omaspotctl stop auto 2>"$tmp/error"; then exit 1; fi
grep -q 'Could not verify hotspot shutdown' "$tmp/error"
if backend/omaspotctl start auto auto 5 auto 0 </dev/null 2>"$tmp/error"; then exit 1; fi
grep -q 'NetworkManager is unavailable' "$tmp/error"

source backend/omaspotctl

# A dispatcher may finish on the final retry. Never sleep past five seconds.
(
  DISPATCH_STATE=$tmp
  sleeps=0
  sleep() {
    [[ $1 == 0.1 ]] || exit 1
    ((++sleeps <= 50)) || exit 1
    if ((sleeps == finish)); then rm "$tmp/address"; fi
  }
  finish=50
  cleanup_firewall
  [[ $sleeps == 0 ]]
  touch "$tmp/address"
  cleanup_firewall
  [[ $sleeps == 50 ]]
  sleeps=0 finish=51
  touch "$tmp/address"
  if cleanup_firewall; then exit 1; fi
  [[ $sleeps == 50 && -f $tmp/address ]]
)

classify_failure "failed to add the hotspot profile: invalid settings" "Start failed"
[[ $FAIL_TITLE == *"create the hotspot profile" ]]
classify_failure "failed to add the hotspot profile: Not authorized" "Start failed"
[[ $FAIL_TITLE == *"denied hotspot access" ]]
classify_failure "firewall: dispatcher did not confirm this activation" "Start failed"
[[ $FAIL_TITLE == *"apply hotspot firewall rules" ]]
classify_failure "Connection activation failed: invalid channel for access-point" "Start failed"
[[ $FAIL_HINT == *"Channel to Auto"* ]]
classify_failure "Connection activation failed: failed to find dnsmasq" "Start failed"
[[ $FAIL_HINT == *"yay -S --needed dnsmasq"* ]]
classify_failure "NetworkManager Python bindings are unavailable" "Start failed"
[[ $FAIL_HINT == *"python-gobject"* ]]

# A NetworkManager outage must preserve the active marker. A later device
# event can rediscover our AP without requiring a restart or another start.
[[ -f "$ACTIVE_MARKER" ]]
printf '%s\n' '#!/bin/bash' 'echo "wlan0:wifi:connected:11111111-1111-4111-8111-111111111111"' >"$tmp/nmcli"
[[ $(backend/omaspotctl status) == $'active\twlan0\t0\t\t\t6\t2437' ]]
printf '%s\n' '#!/bin/bash' 'echo "wlan0:wifi:disconnected:"' >"$tmp/nmcli"
printf '%s\n' '#!/bin/bash' 'echo running' >"$tmp/systemctl"
chmod +x "$tmp/systemctl"
[[ $(backend/omaspotctl status) == inactive* ]]
[[ ! -f "$ACTIVE_MARKER" ]]

# Missing profile-uuid skips nmcli completely on status polls.
rm -f "$HOME/.local/state/omarchy/settings/omaspot/profile-uuid"
: >"$tmp/queries"
[[ $(backend/omaspotctl status --brief) == inactive* ]]
[[ ! -s "$tmp/queries" ]]
echo 11111111-1111-4111-8111-111111111111 > "$HOME/.local/state/omarchy/settings/omaspot/profile-uuid"

# Multi-station output is sorted in pure bash, and auto_upstream_interface handles tabs/spaces.
(
  AP_IFACE=wlan0
  iw() {
    printf 'Station CC:00:00:00:00:03 (on wlan0)\nStation AA:00:00:00:00:01 (on wlan0)\nStation BB:00:00:00:00:02 (on wlan0)\n'
  }
  ip() {
    if [[ $* == *"route get"* ]]; then printf '1.1.1.1\tdev\t eth0  src 10.0.0.1\n'
    elif [[ $* == *neigh* ]]; then printf '10.42.0.11 dev wlan0 lladdr BB:00:00:00:00:02 REACHABLE\n10.42.0.9 FAILED\n'; fi
  }
  sort() { echo "unexpected sort invocation" >&2; exit 1; }
  awk() { echo "unexpected awk invocation" >&2; exit 1; }
  [[ $(auto_upstream_interface) == eth0 ]]
  out=$(scan_clients --snapshot)
  [[ $out == $'stations=3\naa:00:00:00:00:01\t*\t*\tconnected\nbb:00:00:00:00:02\t10.42.0.11\t*\tconnected\ncc:00:00:00:00:03\t*\t*\tconnected' ]]
  chmod() { echo "unexpected chmod invocation" >&2; exit 1; }
  secure_run_dir
  secure_run_dir
)

# Check the literal Wi-Fi payload without logging credentials or invoking a radio.
printf '#!/bin/bash\ncat\n' >"$tmp/qrencode"
chmod +x "$tmp/qrencode"
python3 - <<'PY'
import subprocess
def qr(name, key):
    return subprocess.run(["backend/omaspotctl", "qr"], text=True, capture_output=True,
                          input=name + "\n" + key + "\n")
def escape(value):
    return "".join(chr(92) + c if c in (';', ':', ',', '"', chr(92)) else c for c in value)
for name, key in [('📡' * 8, '1' * 63), (' café;,"&' + chr(92), ' :&,";abc' + chr(92))]:
    result = qr(name, key)
    assert result.returncode == 0 and result.stdout == f"WIFI:S:{escape(name)};T:WPA;P:{escape(key)};;"
for name, key in [('📡' * 9, 'abcdefgh'), ('test', 'bad☃pass'), ('test', 'short'), ('bad\t', 'abcdefgh')]:
    result = qr(name, key)
    assert result.returncode != 0 and not result.stdout
PY
