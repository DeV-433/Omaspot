#!/usr/bin/env bash
# Real NetworkManager dispatcher, private bus, synthetic activation, real iptables.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ ${1:-} != --isolated ]]; then
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  flags=(-Wall -Wextra -Werror -O2 -s -fstack-protector-strong -D_FORTIFY_SOURCE=3 -fPIE -pie -Wl,-z,relro,-z,now)
  if [[ ${SANITIZE:-} ]]; then flags+=(-fsanitize=address,undefined -fno-sanitize-recover=all -g); fi
  gcc "${flags[@]}" backend/dispatcher.c -o "$tmp/real" $(pkg-config --cflags --libs libnm)
  python3 tests/dispatcher-fixture.py | gcc "${flags[@]}" -x c - -o "$tmp/mock" -Wl,--no-as-needed $(pkg-config --cflags --libs libnm)
  sudo -n unshare --net --mount --propagation private --pid --fork --kill-child --mount-proc \
    bash tests/firewall.test.sh --isolated "$(readlink /proc/self/ns/net)" "$(readlink /proc/self/ns/mnt)" "$tmp"
  exit
fi
[[ $$ == 1 && $(readlink /proc/self/ns/net) != "$2" && $(readlink /proc/self/ns/mnt) != "$3" ]]
[[ $(ip -o link show | wc -l) == 1 ]]
for dir in /run /etc/NetworkManager/dispatcher.d /usr/lib/NetworkManager/dispatcher.d; do
  mount -t tmpfs -o mode=0755 tmpfs "$dir"
done
export HOME=/run/test PKEXEC_UID=65534 OMARCHY_PATH=/usr/share/omarchy
mkdir /run/dbus "$HOME"
# Give the isolated test account a real plugin tree without accessing
# any user's home. All these mounts disappear with the test namespace.
awk -F: 'BEGIN{OFS=":"} $3==65534 {$6="/run/test"} {print}' /etc/passwd > /run/passwd
mount --bind /run/passwd /etc/passwd
[[ $(getent passwd 65534 | cut -d: -f6) == "$HOME" ]]
plugins="$HOME/.config/omarchy/plugins"
id=io.github.devanshu.omaspot
plugin="$plugins/$id"
mkdir -p "$plugin/.git" "$HOME/bin"
cat >"$HOME/bin/omarchy-shell" <<'MOCK'
#!/bin/bash
case "$2" in
  listPlugins) echo '[]' ;;
  setPluginEnabled|rescanPlugins) echo ok ;;
  *) exit 1 ;;
esac
MOCK
chmod +x "$HOME/bin/omarchy-shell"
export DBUS_SYSTEM_BUS_ADDRESS=unix:path=/run/dbus/system_bus_socket
dbus-daemon --session --address="$DBUS_SYSTEM_BUS_ADDRESS" --fork
/usr/lib/nm-dispatcher --persist --debug >"$HOME/dispatcher.log" 2>&1 &
trap 'tail -30 "$HOME/dispatcher.log"' ERR
source backend/omaspotctl
PROFILE_UUID=11111111-1111-4111-8111-111111111111
target=/etc/NetworkManager/dispatcher.d/90-omaspot-$PKEXEC_UID
state=/run/omaspot-$PKEXEC_UID
build=$4
admin() {
  local -a args=("$@")
  if [[ $1 == install ]]; then
    mapfile -t chunks < <(base64 -w 60000 "$5")
    digest=$(cat backend/dispatcher.c backend/dispatcher-setup.py | sha256sum)
    args=("${@:1:4}" "${digest%% *}" "${chunks[@]}")
  fi
  /usr/bin/python3 -I -c "$(<backend/dispatcher-install.py)" "${args[@]}"
}
event() { python3 tests/dispatcher-event.py "$1" "${2:-$PROFILE_UUID}" "${3:-wlan0}"; }

# The test has a veth instead of an AP. Replace only libnm's observations.
template=$build/mock
# Unmodified dispatcher must fail closed with no real AP on this bus.
admin install wlan0 eth0 "$PROFILE_UUID" "$build/real"
# Reject malformed staging without disturbing the last usable hook.
before=$(sha256sum "$target")
printf '\177ELF OMASPOT2 ' >"$HOME/broken"
if admin install wlan0 eth0 "$PROFILE_UUID" "$HOME/broken" 2>/dev/null; then exit 1; fi
[[ $(sha256sum "$target") == "$before" ]]
"$target" --probe
if event up >"$HOME/no-ap" 2>&1; then exit 1; fi
[[ ! -e $state/ready ]]
admin install wlan0 eth0 "$PROFILE_UUID" "$template"
[[ $(stat -c '%u:%g:%a' "$target") == 0:0:755 ]]
ip link add wlan0 type veth peer name phone
ip addr add 10.42.0.1/24 dev wlan0
ip link set wlan0 up
ip link set phone up
ip link add eth0 type dummy
ip link set eth0 up
ip addr add 192.0.2.1/24 dev eth0
sysctl -qw net.ipv4.ip_forward=1
iptables -P INPUT DROP
iptables -P FORWARD DROP
iptables -A INPUT -i wlan0 -p tcp --dport 53 -j DROP
baseline=$(iptables -S)
ip route add default via 192.0.2.254 dev eth0
touch /run/link
event up
[[ $(cat "$state/ready") == "$PROFILE_UUID /org/freedesktop/NetworkManager/ActiveConnection/42" ]]
[[ $(iptables -S | grep -c "omaspot-$PROFILE_UUID") == 5 ]]
# Inject Ethernet frames at the phone end, then check actual kernel counters.
python3 - <<'PY'
import socket, struct
s = socket.socket(socket.AF_PACKET, socket.SOCK_RAW)
s.bind(("phone", 0))
def send(src, dst, sport, dport):
    udp = struct.pack("!HHHH", sport, dport, 8, 0)
    ip = struct.pack("!BBHHHBBH4s4s", 0x45, 0, 28, 1, 0, 64, 17, 0,
                     socket.inet_aton(src), socket.inet_aton(dst))
    n = sum(struct.unpack("!10H", ip))
    while n >> 16:
        n = (n & 65535) + (n >> 16)
    ip = ip[:10] + struct.pack("!H", n ^ 65535) + ip[12:]
    peer = socket.socket(socket.AF_PACKET, socket.SOCK_RAW)
    peer.bind(("wlan0", 0))
    mac = peer.getsockname()[4]
    s.send(mac + s.getsockname()[4] + b"\x08\x00" + ip + udp)
send("0.0.0.0", "255.255.255.255", 68, 67)
send("10.42.0.2", "10.42.0.1", 68, 67)
send("10.42.0.2", "10.42.0.1", 4444, 53)
send("10.42.0.2", "10.42.0.1", 4444, 22)
send("10.42.0.2", "192.0.2.2", 4444, 53)
PY
sleep 0.1
iptables -nvxL INPUT
[[ $(iptables -nvxL FORWARD | awk '/omaspot-/ {print $1}') == 1 ]]
[[ $(iptables -nvxL INPUT | head -1) == *"DROP 1 packets"* ]]
[[ $(iptables -nvxL INPUT | awk '/omaspot-/ {n+=$1} END {print n}') == 3 ]]
# Queue replay and stale down must preserve one active set.
before=$(stat -c '%i %y' "$state/address")
event up
event reapply
[[ $(stat -c '%i %y' "$state/address") == "$before" ]]
[[ $(iptables -nvxL INPUT | awk '/omaspot-/ {n+=$1} END {print n}') == 3 ]]
# A missing final rule must fail the entire batch check.
iptables -D FORWARD -i wlan0 -o eth0 -s 10.42.0.0/24 -m comment --comment "omaspot-$PROFILE_UUID" -j ACCEPT
event reapply
[[ $(iptables -S | grep -c "omaspot-$PROFILE_UUID") == 5 ]]
iptables -D INPUT -i wlan0 -p tcp --dport 53 -s 10.42.0.0/24 -d 10.42.0.1 -m comment --comment "omaspot-$PROFILE_UUID" -j ACCEPT
event reapply
event down
[[ $(iptables -S | grep -c "omaspot-$PROFILE_UUID") == 5 ]]
rm /run/link
event down
[[ $(iptables -S) == "$baseline" && ! -e $state/ready && ! -e $state/address ]]
touch /run/link
event up
iptables -D INPUT -i wlan0 -p tcp --dport 53 -s 10.42.0.0/24 -d 10.42.0.1 -m comment --comment "omaspot-$PROFILE_UUID" -j ACCEPT
rm /run/link
event down
[[ $(iptables -S) == "$baseline" && ! -e $state/address ]]
echo 'Normal, duplicate, stale, batch fallback and reapply events passed'
other=22222222-2222-4222-8222-222222222222
touch /run/link
event up "$other"
event up "$PROFILE_UUID" wlan1
[[ $(iptables -S) == "$baseline" ]]
for prop in wifi ap shared interface permissions ethernet; do
  echo "$prop" >/run/link
  if event up >"$HOME/rejected" 2>&1; then exit 1; fi
  [[ $(iptables -S) == "$baseline" && ! -e $state/ready ]]
done
: >/run/link
ip route del default
if event up >"$HOME/rejected" 2>&1; then exit 1; fi
ip route add default via 192.0.2.254 dev eth0
# A more specific route can override the approved default interface.
ip route add 1.1.1.1/32 dev wlan0
if event up >"$HOME/rejected" 2>&1; then exit 1; fi
[[ $(iptables -S) == "$baseline" && ! -e $state/ready ]]
ip route del 1.1.1.1/32 dev wlan0
ip addr add 10.42.1.1/24 dev wlan0
if event up >"$HOME/rejected" 2>&1; then exit 1; fi
ip addr del 10.42.1.1/24 dev wlan0
ip addr add 10.42.1.1/24 dev wlan0 label wlan0:alias
if event up >"$HOME/rejected" 2>&1; then echo "Accepted ambiguous labeled address"; exit 1; fi
ip addr del 10.42.1.1/24 dev wlan0
ip addr del 10.42.0.1/24 dev wlan0
for address in 10.42.0.1/25 10.43.0.1/24; do
  ip addr add "$address" dev wlan0
  if event up >"$HOME/rejected" 2>&1; then exit 1; fi
  ip addr del "$address" dev wlan0
done
ip addr add 10.42.0.1/24 dev wlan0
echo stale >"$state/ready"
event down
[[ $(iptables -S) == "$baseline" ]]
echo 'Identity, radio mode, permission, route and address checks passed'

# Simulate a missing down (daemon interruption). An unrelated activation
# on the same radio must retire stale rules without granting new ones.
event up
rm /run/link
event up "$other"
[[ $(iptables -S) == "$baseline" ]]
echo 'Missed down recovery passed'

touch /run/link
printf %s -I >/run/fault
if event up >"$HOME/rejected" 2>&1; then exit 1; fi
[[ $(iptables -S) == "$baseline" && ! -e $state/ready ]]
printf kill >/run/fault
if event up >"$HOME/rejected" 2>&1; then exit 1; fi
[[ $(iptables -S | grep -c "omaspot-$PROFILE_UUID") == 4 && -s $state/address && ! -e $state/ready ]]
rm /run/link
event down
[[ $(iptables -S) == "$baseline" ]]
echo 'Partial install and SIGKILL recovery passed'

touch /run/link
printf %s -D >/run/fault
event up
rm /run/link
if event down >"$HOME/rejected" 2>&1; then exit 1; fi
[[ $(iptables -S | grep -c "omaspot-$PROFILE_UUID") == 1 && -s $state/address && ! -e $state/ready ]]
if admin remove >"$HOME/rejected" 2>&1; then exit 1; fi
[[ -x $target ]]
rm /run/fault
event down
[[ $(iptables -S) == "$baseline" ]]
echo 'Deletion failure and retry passed'

# Exercise the real Omarchy lifecycle scripts with a stubbed shell IPC.
# Disable leaves the plugin in place. Broken symlinks also count as present.
PATH="$HOME/bin:$PATH" /usr/bin/omarchy-plugin-disable "$id"
event up "$other" wlan1
[[ -x $target && ! -e $state/missing ]]
mv "$plugin" "$plugin.saved"
ln -s /nonexistent "$plugin"
event up "$other" wlan1
[[ ! -e $state/missing ]]
rm "$plugin"
event up "$other" wlan1
[[ -s $state/missing && -x $target ]]
event up "$other" wlan1
[[ -x $target ]]
mv "$plugin.saved" "$plugin"
event up "$other" wlan1
[[ ! -e $state/missing && -x $target ]]
mv "$plugins" "$plugins.offline"
event up "$other" wlan1
[[ ! -e $state/missing && -x $target ]]
ln -s "$HOME/bin" "$plugins"
event up "$other" wlan1
[[ ! -e $state/missing && -x $target ]]
rm "$plugins"
mv "$plugins.offline" "$plugins"
echo 'Disable, temporary moves, missing parent and symlink safety passed'

touch /run/link
event up
PATH="$HOME/bin:$PATH" /usr/bin/omarchy-plugin-remove "$id" --yes
[[ ! -e $plugin ]]
printf %s -D >/run/fault
if event up "$other" wlan1 >"$HOME/rejected" 2>&1; then exit 1; fi
[[ -s $state/address && -x $target ]]
rm /run/fault
event up "$other" wlan1
[[ -s $state/missing && -x $target && $(iptables -S) == "$baseline" ]]
# Age the root-owned observation instead of waiting a minute.
echo 0 >"$state/missing"
touch "$state/address.new" "$state/ready.new"
event up "$other" wlan1
[[ ! -e $target && ! -e $state && $(iptables -S) == "$baseline" ]]
echo 'Automatic retirement after actual plugin removal passed'
mkdir -p "$plugin"
admin install wlan0 eth0 "$PROFILE_UUID" "$template"

# Replace a previous approval, then remove all owned state.
touch /run/link
event up
admin install wlan0 eth0 "$other" "$template"
[[ $(iptables -S) == "$baseline" ]]
event up
[[ $(iptables -S) == "$baseline" ]]
event up "$other"
[[ $(iptables -S | grep -c "omaspot-$other") == 5 ]]
admin remove
admin remove
[[ ! -e $target && ! -e $state && $(iptables -S) == "$baseline" ]]
if admin install 'bad name' eth0 "$PROFILE_UUID" "$template" 2>/dev/null; then exit 1; fi
if admin install wlan0 wlan0 "$PROFILE_UUID" "$template" 2>/dev/null; then exit 1; fi
echo unrelated >"$target"
if admin remove 2>/dev/null; then exit 1; fi
[[ $(cat "$target") == unrelated ]]
rm "$target"
ln -s "$HOME/ready" "$target"
if admin install wlan0 eth0 "$PROFILE_UUID" "$template" 2>/dev/null; then exit 1; fi
if grep -Eq 'AddressSanitizer|LeakSanitizer|runtime error:|GLib.*CRITICAL' "$HOME/dispatcher.log"; then exit 1; fi
echo 'Replacement, removal and unrelated-file protection passed'
