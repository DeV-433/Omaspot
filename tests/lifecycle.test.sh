#!/usr/bin/env bash
# End-to-end backend protocol with no real radios, D-Bus writes or privileges.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp" PATH="$tmp:$PATH"
ctl=backend/omaspotctl
run="$HOME/.local/state/omarchy/settings/omaspot"
first=$("$ctl" generate-key)
second=$("$ctl" generate-key)
[[ $first =~ ^[A-Za-z0-9_-]{20}$ && $first != "$second" ]]
export uuid=11111111-1111-4111-8111-111111111111
export other=22222222-2222-4222-8222-222222222222
cat >"$tmp/mock" <<'MOCK'
#!/bin/bash
echo "${0##*/} $*" >>"$HOME/calls"
case "${0##*/} $*" in
  "nmcli -t -f DEVICE,TYPE,STATE device status")
    echo "wlan0:wifi:connected"
    echo "bad:wifi:disconnected"
    [[ ${single:-} ]] || echo "wlan1:wifi:disconnected"
    ;;
  "nmcli -t -f DEVICE,TYPE,STATE,CONNECTION device status")
    printf 'eth0:ethernet:connected:LAN\nwlan0:wifi:connected:Home\n' ;;
  "nmcli -g WIFI-PROPERTIES.AP device show bad") echo no ;;
  "nmcli -g WIFI-PROPERTIES.AP device show "*) echo yes ;;
  "nmcli -g GENERAL.TYPE device show wlan"*) echo wifi ;;
  "nmcli -g GENERAL.TYPE device show eth0") echo ethernet ;;
  "nmcli -g GENERAL.CON-PATH device show "*)
    echo "${activation:-/org/freedesktop/NetworkManager/ActiveConnection/42}" ;;
  "nmcli -t -f DEVICE,TYPE,STATE,CON-UUID device status")
    echo "eth0:ethernet:connected:$other"
    if [[ -f $HOME/active ]]; then echo "wlan1:wifi:connected:$uuid"; fi ;;
  "nmcli -t -f UUID connection show") printf '%s\n' "$other" "$uuid" ;;
  "nmcli -w 30 connection up uuid $uuid ifname "*) touch "$HOME/active" ;;
  "nmcli -w 20 connection down uuid $uuid") rm -f "$HOME/active" ;;
  "nmcli device disconnect wlan0"|"nmcli connection delete uuid $uuid") ;;
  "ip -o route get "*) echo "1.1.1.1 dev ${route:-eth0} src 10.0.0.1" ;;
  "ip -4 -o addr show "*) echo '2: wlan1 inet 10.42.0.1/24 scope global wlan1' ;;
  "iw dev "*" link")
    if [[ ${broken:-} ]]; then exit 1; fi
    if [[ $2 == wlan0 ]]; then printf 'Connected to router\n freq: 5180\n'; else echo 'Not connected.'; fi ;;
  "iw dev wlan1 info") echo 'type AP' ;;
  "python3 -c "*) [[ ! ${missing:-} ]] ;;
  "python3 "*"nm-add-profile.py Omaspot hotspot")
    cat >"$HOME/profile"
    echo "$uuid" ;;
  "systemd-run "*)
    if [[ ${deny:-} ]]; then echo "Interactive authentication required" >&2; exit 1; fi
    printf '%s\n' "$@" >"$HOME/unit" ;;
  "pkexec "*)
    if [[ ${deny_cleanup:-} && $* == *" -D "* ]]; then exit 126; fi
    ;;
  "systemctl "*) echo running ;;
  *) exit 1 ;;
esac
MOCK
chmod +x "$tmp/mock"
for cmd in nmcli ip iw python3 pkexec systemd-run dnsmasq ufw iptables omarchy-shell journalctl rfkill pacman systemctl busctl; do
  ln -s mock "$tmp/$cmd"
done
start() { "$ctl" start auto auto 2.4 auto 0 <<< $'Demo\ntest-pass'; }
[[ $("$ctl" interfaces) == $'eth0\tethernet\tconnected' ]]
[[ $("$ctl" doctor --dnsmasq) == $'ok\tdnsmasq\tdnsmasq\tblocking' ]]
if grep -q '^python3 ' "$tmp/calls"; then exit 1; fi
missing=1 "$ctl" doctor >"$tmp/doctor"
grep -q $'missing\tgi.NM\tpython-gobject' "$tmp/doctor"
if missing=1 start 2>"$tmp/err"; then exit 1; fi
grep -q 'bindings are missing' "$tmp/err"
for route in wlan0 wlan9; do
  if route="$route" broken=1 start 2>"$tmp/err"; then exit 1; fi
  grep -q 'Wi-Fi sharing is disabled' "$tmp/err"
done
unset route
if broken=1 start 2>"$tmp/err"; then exit 1; fi
grep -q 'verify Wi-Fi' "$tmp/err"
if grep -Eq 'device disconnect|connection (delete|up)|pkexec' "$tmp/calls"; then exit 1; fi
# Parallel starts must not modify the profile or firewall.
(
  flock -n 9
  if start 2>"$tmp/err"; then exit 1; fi
  grep -q 'operation is in progress' "$tmp/err"
) 9>"$run/action.lock"
# A different active UUID and corrupt ownership data must never be adopted.
echo 'invalid' >"$run/profile-uuid"
[[ $("$ctl" status) == inactive* ]]
"$ctl" stop auto
if grep -q 'connection down' "$tmp/calls"; then exit 1; fi
# A legacy marker must never skip fresh rule installation.
echo 'wlan1 eth0' >"$run/firewall-rules"
start
[[ $(sed -n '3,6p' "$tmp/profile") == $'wlan1\nbg\n0\nAUTO' ]]
[[ $(cat "$run/profile-uuid") == "$uuid" ]]
[[ $(grep -c '^systemd-run ' "$tmp/calls") == 1 ]]
[[ $(grep -c '^--property=ExecStartPost=!/usr/bin/iptables -w 5 -I ' "$tmp/unit") == 5 ]]
[[ $(grep -c '^--property=ExecStopPost=-!/usr/bin/iptables -w 5 -D ' "$tmp/unit") == 5 ]]
grep -qx 'DynamicUser=yes' "$tmp/unit"
grep -qx 'CapabilityBoundingSet=CAP_NET_ADMIN' "$tmp/unit"
grep -qx 'NoNewPrivileges=yes' "$tmp/unit"
grep -qx -- "--unit=omaspot-$uuid.service" "$tmp/unit"
if grep -Eq 'device disconnect|connection delete|test-pass' "$tmp/calls"; then exit 1; fi
[[ $("$ctl" status) == active* ]]
"$ctl" stop auto
[[ ! -e $run/runtime-firewall && ! -e $tmp/active ]]
if grep -q '^pkexec ' "$tmp/calls"; then exit 1; fi
# With only the connected station available, preserve 2.4 GHz and disconnect
# only after the helper succeeds. Replace only our exact UUID.
single=1 start
[[ $(sed -n '3,4p' "$tmp/profile") == $'wlan0\nbg' ]]
grep -q "connection delete uuid $uuid" "$tmp/calls"
grep -q 'device disconnect wlan0' "$tmp/calls"
rm "$tmp/active"
[[ $("$ctl" status) == inactive* ]]
[[ ! -e $run/runtime-firewall ]]
# Reject malformed D-Bus paths before requesting authorization.
: >"$tmp/calls"
if activation='/bad path' start >"$tmp/report" 2>"$tmp/err"; then exit 1; fi
if grep -q '^systemd-run ' "$tmp/calls"; then exit 1; fi
[[ ! -e $tmp/active ]]
# A denied unit request must shut down the newly created AP.
: >"$tmp/calls"
if deny=1 start >"$tmp/report" 2>"$tmp/err"; then exit 1; fi
grep -q 'authorization was declined' "$tmp/err"
[[ ! -e $tmp/active && ! -e $run/runtime-firewall ]]
[[ $(grep -c '^systemd-run ' "$tmp/calls") == 1 ]]
if grep -Eq "connection (delete|down) (id|uuid $other)|test-pass" "$tmp/calls" "$tmp/report"; then exit 1; fi
# Preserve the legacy retry path for interrupted pre-upgrade cleanup.
start
read -r boot </proc/sys/kernel/random/boot_id
echo "$boot wlan1 eth0 10.42.0.1/24 $uuid 1" >"$run/runtime-firewall"
if deny_cleanup=1 "$ctl" stop auto 2>"$tmp/err"; then exit 1; fi
[[ -s $run/runtime-firewall && ! -e $tmp/active ]]
"$ctl" stop auto
[[ ! -e $run/runtime-firewall ]]
# Detect missing iw regardless of software installed on the test host.
mkdir "$tmp/limited"
ln -s /bin/bash "$tmp/limited/bash"
[[ $(PATH="$tmp/limited" "$ctl" doctor --dnsmasq) == $'missing\tdnsmasq\tdnsmasq\tblocking' ]]
PATH="$tmp/limited" "$ctl" doctor >"$tmp/doctor"
grep -q $'missing\tiw\tiw\tblocking' "$tmp/doctor"
echo 'Lifecycle checks passed'
