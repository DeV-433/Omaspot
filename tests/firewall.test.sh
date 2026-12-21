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
PROFILE_UUID=11111111-1111-4111-8111-111111111111
ufw() { :; }
timeout() { :; }
pkexec() { shift 2; "$@"; }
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
ensure_firewall_rules wlan0 eth0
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
cleanup_firewall
[[ $(iptables -S) == "$baseline" ]]
ensure_firewall_rules wlan0 eth0
firewall_rule -D 2 wlan0 eth0 10.42.0.1/24 "$PROFILE_UUID"
cleanup_firewall
[[ $(iptables -S) == "$baseline" ]]
echo 'Isolated firewall checks passed'
