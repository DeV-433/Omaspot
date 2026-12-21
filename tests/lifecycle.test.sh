#!/usr/bin/env bash
# End-to-end backend protocol with no real radios, D-Bus writes or privileges.
set -euo pipefail
trap 'echo "Test failed at ${BASH_SOURCE[0]}:$LINENO" >&2' ERR
cd "$(dirname "$0")/.."
pkg-config --print-errors --exists libnm
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp" PATH="$tmp:$PATH"
cp -r backend "$tmp/"
ctl="$tmp/backend/omaspotctl"
# The mock installation is user-owned. Simulate the ownership check only
# for this file without touching real system locations.
sed -i 's/if st.st_uid or/if st.st_uid != os.getuid() or/' "$tmp/backend/dispatcher-setup.py"
cat >"$tmp/stat" <<'MOCK'
#!/bin/bash
if [[ $* == "-c %u:%a $HOME/dispatcher" ]]; then echo 0:755; else exec /usr/bin/stat "$@"; fi
MOCK
chmod +x "$tmp/stat"
cat >"$tmp/gcc" <<'MOCK'
#!/bin/bash
echo build >>"$HOME/builds"
exec /usr/bin/gcc "$@"
MOCK
chmod +x "$tmp/gcc"
sed -i 's|^DISPATCHER=.*|DISPATCHER="$HOME/dispatcher"|;s|^DISPATCH_STATE=.*|DISPATCH_STATE="$HOME"|' "$ctl"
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
  "nmcli -g GENERAL.CON-PATH device show "*) echo /org/freedesktop/NetworkManager/ActiveConnection/42 ;;
  "nmcli -t -f DEVICE,TYPE,STATE,CON-UUID device status")
    echo "eth0:ethernet:connected:$other"
    if [[ -f $HOME/active ]]; then echo "wlan1:wifi:connected:$uuid"; fi ;;
  "nmcli -t -f UUID connection show") printf '%s\n' "$other" "$uuid" ;;
  "nmcli -w 30 connection up uuid $uuid ifname "*) touch "$HOME/active"
    if [[ ! ${skip_ready:-} ]]; then echo "$uuid /org/freedesktop/NetworkManager/ActiveConnection/${path_id:-42}" >"$HOME/ready"; fi ;;
  "nmcli -w 20 connection down uuid $uuid") rm -f "$HOME/active" "$HOME/ready" ;;
  "nmcli device disconnect wlan0"|"nmcli connection delete uuid $uuid") ;;
  "ip -o route get "*) [[ -z ${no_route:-} ]] || exit 1; echo "1.1.1.1 dev ${route:-eth0} src 10.0.0.1" ;;
  "ip -4 -o addr show "*) echo '2: wlan1 inet 10.42.0.1/24 scope global wlan1' ;;
  "iw dev "*" link")
    if [[ ${broken:-} ]]; then exit 1; fi
    if [[ $2 == wlan0 ]]; then printf 'Connected to router\n freq: 5180\n'; else echo 'Not connected.'; fi ;;
  "iw dev wlan1 info") echo 'type AP' ;;
  "python3 -c "*) [[ ! ${missing:-} ]] ;;
  "python3 "*"nm-add-profile.py Omaspot hotspot")
    cat >"$HOME/profile"
    echo "$OMASPOT_UUID" ;;
  "pkexec "*)
    if [[ ${deny_cleanup:-} && $* == *" -D "* ]]; then exit 126; fi
    if [[ ${deny:-} ]]; then exit 126; fi
    if [[ $7 == install ]]; then
      printf '%s' "${@:12}" | base64 -d >"$HOME/dispatcher"
      hash=$(sha256sum "$HOME/dispatcher" | cut -d' ' -f1)
      printf '\nOMASPOT2 %s %s %s %s %s %s\n' "$UID" "$8" "$9" "${10}" "${11}" "$hash" >>"$HOME/dispatcher"
      chmod 755 "$HOME/dispatcher"
    elif [[ $7 == remove ]]; then rm -f "$HOME/dispatcher"; fi ;;
  "sleep "*) exit 0 ;;
  "systemctl "*) echo running ;;
  *) exit 1 ;;
esac
MOCK
chmod +x "$tmp/mock"
for cmd in nmcli ip iw python3 pkexec dnsmasq ufw iptables iptables-restore omarchy-shell journalctl rfkill pacman systemctl busctl sleep; do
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
  rc=0
  route="$route" broken=1 start 2>"$tmp/err" || rc=$?
  [[ $rc == 46 ]]
  grep -q 'Ethernet required' "$tmp/err"
done
# Avoid suggesting Auto when the default connection itself cannot be shared.
rc=0
route=wlan0 "$ctl" start auto eth0 2.4 auto 0 <<< $'Demo\ntest-pass' 2>"$tmp/err" || rc=$?
[[ $rc == 46 ]] && ! grep -q Auto "$tmp/err" || exit 1
unset route
rc=0
no_route=1 start 2>"$tmp/err" || rc=$?
[[ $rc == 45 ]]
grep -q 'Connect Ethernet' "$tmp/err"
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
# No privilege request before the in-panel setup confirmation.
approve() { "$ctl" start-approved auto auto 2.4 auto 0 "$1" <<< $'Demo\ntest-pass'; }
rc=0
start >"$tmp/pair" || rc=$?
[[ $rc == 42 && $(cat "$tmp/pair") == wlan1/eth0 ]]
if grep -Eq 'device disconnect|connection delete|^pkexec ' "$tmp/calls"; then exit 1; fi
if deny=1 approve wlan1/eth0 2>"$tmp/err"; then exit 1; fi
grep -q 'cancelled' "$tmp/err"
[[ ! -e $tmp/active && ! -e $tmp/dispatcher ]]
uuid=$(cat "$run/profile-uuid")
[[ $uuid =~ ^[0-9a-f-]{36}$ ]]
: >"$tmp/calls"
approve wlan1/eth0
[[ $(sed -n '3,6p' "$tmp/profile") == $'wlan1\nbg\n0\nAUTO' ]]
[[ $("$ctl" status) == active* ]]
if "$ctl" remove-dispatcher 2>"$tmp/err"; then exit 1; fi
"$ctl" stop auto
# Reuse the same approval across restarts and credential/band changes.
for i in {1..5}; do
  "$ctl" start auto auto 5 manual 36 <<< $'Different\nnew password'
  "$ctl" stop auto
done
[[ $(cat "$run/profile-uuid") == "$uuid" ]]
[[ $(grep -c '^pkexec ' "$tmp/calls") == 1 ]]
if grep -Eq "connection (delete|down) (id|uuid $other)|test-pass|new password" "$tmp/calls"; then exit 1; fi
# Reject a stale approval when the preferred radio changes.
rc=0
single=1 approve wlan1/eth0 >"$tmp/pair" || rc=$?
[[ $rc == 42 && $(cat "$tmp/pair") == wlan0/eth0 ]]
single=1 approve wlan0/eth0
[[ $(sed -n '3,4p' "$tmp/profile") == $'wlan0\nbg' ]]
grep -q "connection delete uuid $uuid" "$tmp/calls"
grep -q 'device disconnect wlan0' "$tmp/calls"
rm "$tmp/active" "$tmp/ready"
[[ $("$ctl" status) == inactive* ]]
[[ $(grep -c '^pkexec ' "$tmp/calls") == 2 ]]
[[ $(wc -l <"$tmp/builds") == 2 ]] # cancelled build and approved build only
cp "$tmp/backend/dispatcher.c" "$tmp/src"
echo '#error broken source' >>"$tmp/backend/dispatcher.c"
cp "$tmp/dispatcher" "$tmp/original"
if single=1 approve wlan0/eth0 >"$tmp/report" 2>&1; then exit 1; fi
grep -q 'Could not build' "$tmp/report"
cmp "$tmp/dispatcher" "$tmp/original"
[[ $(grep -c '^pkexec ' "$tmp/calls") == 2 ]]
mv "$tmp/src" "$tmp/backend/dispatcher.c"
# Changed helper contents require approval too. An old ready record is
# never proof that the latest activation installed its rules.
echo '# changed' >>"$tmp/dispatcher"
rc=0
single=1 start >/dev/null || rc=$?
[[ $rc == 42 ]]
if path_id=41 approve wlan1/eth0 >"$tmp/report" 2>"$tmp/err"; then exit 1; fi
[[ ! -e $tmp/active && ! -e $tmp/ready ]]
grep -q 'did not confirm' "$tmp/report"
echo "$uuid /org/freedesktop/NetworkManager/ActiveConnection/42" >"$tmp/ready"
touch "$tmp/address"
if skip_ready=1 start >"$tmp/report" 2>"$tmp/err"; then exit 1; fi
grep -q 'did not confirm' "$tmp/report"
grep -q 'rollback incomplete' "$tmp/report"
rm "$tmp/address"
[[ ! -e $tmp/active ]]
mv "$tmp/backend/dispatcher-install.py" "$tmp/installer"
touch "$tmp/backend/dispatcher-install.py"
if "$ctl" remove-dispatcher 2>"$tmp/err"; then exit 1; fi
[[ -x $tmp/dispatcher ]]
mv "$tmp/installer" "$tmp/backend/dispatcher-install.py"
"$ctl" remove-dispatcher
[[ ! -e $tmp/dispatcher ]]
approve wlan1/eth0
# Recovery for an interrupted previous-version cleanup.
read -r boot </proc/sys/kernel/random/boot_id
echo "$boot wlan1 eth0 10.42.0.1/24 $uuid 1" >"$run/runtime-firewall"
if deny_cleanup=1 "$ctl" stop auto 2>"$tmp/err"; then exit 1; fi
[[ -s $run/runtime-firewall && ! -e $tmp/active ]]
"$ctl" stop auto
[[ ! -e $run/runtime-firewall ]]
"$ctl" remove-dispatcher
# Detect missing iw regardless of software installed on the test host.
mkdir "$tmp/limited"
ln -s /bin/bash "$tmp/limited/bash"
[[ $(PATH="$tmp/limited" "$ctl" doctor --dnsmasq) == $'missing\tdnsmasq\tdnsmasq\tblocking' ]]
PATH="$tmp/limited" "$ctl" doctor >"$tmp/doctor"
grep -q $'missing\tiw\tiw\tblocking' "$tmp/doctor"
ln -s "$tmp/mock" "$tmp/limited/ufw"
PATH="$tmp/limited" "$ctl" doctor >"$tmp/doctor"
grep -q $'missing\tiptables-restore\tiptables\tblocking' "$tmp/doctor"
[[ $(grep '^install' "$tmp/doctor" | grep -ow iptables | wc -l) == 1 ]]
echo 'Lifecycle checks passed'
