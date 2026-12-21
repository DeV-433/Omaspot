#!/usr/bin/env bash
# Optional Linux integration test. All rule and link changes are isolated.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ ${1:-} != --isolated ]]; then
  exec sudo -n unshare --net -- bash tests/firewall.test.sh --isolated
fi
[[ $(readlink /proc/self/ns/net) != "$(readlink /proc/1/ns/net)" ]]
[[ $(ip -o link show | wc -l) == 1 ]]
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME=$tmp
source backend/omaspotctl
secure_run_dir
ufw() { :; }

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
# systemd runs in the host namespace. Explicitly join this test namespace
# for every command in the unit and use its private abstract D-Bus socket.
PROFILE_UUID=$(cat /proc/sys/kernel/random/uuid)
unit="omaspot-$PROFILE_UUID.service"
netns="/proc/$$/ns/net"
[[ $(readlink "$netns") != "$(readlink /proc/1/ns/net)" ]]
cat >"$tmp/bus.conf" <<CONF
<busconfig>
  <type>system</type>
  <listen>unix:abstract=omaspot-$PROFILE_UUID</listen>
  <policy context="default">
    <allow user="*"/><allow own="*"/><allow send_destination="*"/><allow receive_sender="*"/>
  </policy>
</busconfig>
CONF
dbus-daemon --config-file="$tmp/bus.conf" --fork --print-address=1 --print-pid=1 >"$tmp/bus"
bus=$(head -1 "$tmp/bus")
buspid=$(tail -1 "$tmp/bus")
peer=''
cleanup() {
  systemctl stop "$unit" >/dev/null 2>&1 || true
  if [[ -n $peer ]]; then kill "$peer" 2>/dev/null || true; fi
  if [[ -n $buspid ]]; then kill "$buspid" 2>/dev/null || true; fi
  rm -rf "$tmp"
}
trap cleanup EXIT
start_peer() {
  if [[ -n $peer ]]; then kill "$peer" 2>/dev/null || true; wait "$peer" || true; fi
  : >"$tmp/ready"
  DBUS_SYSTEM_BUS_ADDRESS="$bus" python3 tests/fake-networkmanager.py "${1:-$PROFILE_UUID}" >"$tmp/ready" &
  peer=$!
  for i in {1..100}; do [[ -s $tmp/ready ]] && return 0; sleep 0.03; done
  return 1
}
nmcli() { echo /org/freedesktop/NetworkManager/ActiveConnection/42; }
systemd-run() {
  [[ $(readlink "$netns") != "$(readlink /proc/1/ns/net)" ]] || return 1
  local -a args=()
  local arg
  for arg; do
    if [[ ${fail_insert:-} && $arg == --property=ExecStartPost=*' -I FORWARD '* ]]; then
      arg=--property=ExecStartPost=/usr/bin/false
    fi
    if [[ ${pause_insert:-} && $arg == /usr/bin/python3 ]]; then
      args+=("--property=ExecStartPost=/usr/bin/sleep 2")
    fi
    args+=("$arg")
  done
  command systemd-run --property="NetworkNamespacePath=$netns" \
    --setenv="DBUS_SYSTEM_BUS_ADDRESS=$bus" "${args[@]}"
}
assert_gone() {
  for i in {1..150}; do
    if [[ $(systemctl show "$unit" -p LoadState --value) == not-found ]]; then
      [[ $(iptables -S) == "$baseline" ]] || { iptables -S; return 1; }
      return 0
    fi
    sleep 0.04
  done
  journalctl -u "$unit" -n 12 --no-pager
  return 1
}
start_unit() {
  ensure_firewall_rules wlan0 eth0 || {
    cat "$LOG_FILE"; journalctl -u "$unit" -n 16 -o cat --no-pager; return 1
  }
  [[ $(iptables -S | grep -c "omaspot-$PROFILE_UUID") == 5 ]] || { iptables -S; return 1; }
}
start_peer
start_unit
pid=$(systemctl show "$unit" -p MainPID --value)
[[ $(readlink "/proc/$pid/ns/net") == "$(readlink "$netns")" ]]
awk '/^(Uid|CapEff|CapBnd|NoNewPrivs|VmRSS):/ {print}' "/proc/$pid/status"
awk '/^Uid:/ {if ($2 == 0) exit 1} /^CapEff:/ {if ($2 != "0000000000000000") exit 1}
     /^NoNewPrivs:/ {if ($2 != 1) exit 1}' "/proc/$pid/status"
awk '/^(Pss|Private_Clean|Private_Dirty):/ {print}' "/proc/$pid/smaps_rollup"
ticks=$(awk '{print $14+$15}' "/proc/$pid/stat")
sleep 5
echo "Watcher CPU ticks in 5s: $(( $(awk '{print $14+$15}' "/proc/$pid/stat") - ticks )) at $(getconf CLK_TCK) Hz"
if ensure_firewall_rules wlan0 eth0; then echo 'Duplicate unit accepted'; exit 1; fi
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
kill -USR1 "$peer"
assert_gone
echo 'State change cleanup passed'
start_peer
start_unit
kill -USR2 "$peer"
assert_gone
echo 'Activation removal passed'
start_peer
start_unit
kill "$peer"
wait "$peer" || true
peer=''
assert_gone
echo 'Manager disappearance passed'
start_peer
start_unit
systemctl kill --signal=KILL --kill-whom=main "$unit"
assert_gone
echo 'Watcher SIGKILL cleanup passed'
start_unit
build_rule -D 2 wlan0 eth0 10.42.0.1/24 "$PROFILE_UUID"
"${cmd[@]}"
systemctl stop "$unit"
assert_gone
echo 'Missing rule and explicit stop passed'
if fail_insert=1 ensure_firewall_rules wlan0 eth0; then exit 1; fi
assert_gone
echo 'Partial insertion rollback passed'
start_peer "$(cat /proc/sys/kernel/random/uuid)"
for attempt in {1..5}; do
  if ensure_firewall_rules wlan0 eth0; then exit 1; fi
  assert_gone
done
echo 'Wrong activation UUID rejected five times'

# Disconnect while the unit is activating, after the five insertions.
start_peer
pause_insert=1 ensure_firewall_rules wlan0 eth0 &
launcher=$!
for i in {1..100}; do
  if [[ $(iptables -S | grep -c "omaspot-$PROFILE_UUID") == 5 ]]; then break; fi
  sleep 0.03
done
[[ $(iptables -S | grep -c "omaspot-$PROFILE_UUID") == 5 ]]
kill -USR1 "$peer"
wait "$launcher" || true
assert_gone
echo 'Mid-start disconnect cleanup passed'
start_peer
start_unit
kill "$buspid"
buspid=''
assert_gone
echo 'Private bus failure cleanup passed'
journalctl -u "$unit" --no-pager -o cat >"$tmp/journal"
grep -q 'Hotspot activation is absent' "$tmp/journal"
if grep -E 'code=dumped|Traceback' "$tmp/journal"; then
  echo "Unexpected watcher crash" >&2
  exit 1
fi
