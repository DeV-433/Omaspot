#!/usr/bin/python3 -I
# Omaspot dispatcher v1
"""Installed as a self-contained root-owned NetworkManager dispatcher."""
import os
import sys

# Replaced only during installation. No configuration from the user's home.
APPROVAL = None


def event(args, env):
    if args[1:] == ["--retire"]:
        return "--retire"
    if len(args) != 3 or args[1] != WIFI or args[2] not in ("up", "down", "reapply"):
        return None
    if env.get("CONNECTION_UUID") == UUID:
        return args[2]
    # Recover a missed down when this radio next becomes a station.
    if os.path.isfile(f"/run/omaspot-{UID}/address"):
        return "down"
    return None


if __name__ == "__main__":
    if os.geteuid() != 0 or not APPROVAL:
        sys.exit(1)
    UID, WIFI, UPLINK, UUID = APPROVAL
    action = event(sys.argv, os.environ)
    if not action:
        sys.exit(0)

import fcntl
import ipaddress
from pathlib import Path
import pwd
import subprocess


def run(*args, check=True):
    return subprocess.run(args, check=check, text=True, stdout=subprocess.PIPE,
                          env={"LC_ALL": "C", "PATH": "/usr/bin"}, timeout=4)


def live():
    """Consult NetworkManager directly. Event data alone never grants access."""
    import gi
    gi.require_version("NM", "1.0")
    from gi.repository import NM

    client = NM.Client.new(None)
    device = client.get_device_by_iface(WIFI)
    active = device and device.get_active_connection()
    if not active or active.get_uuid() != UUID or active.get_state() != NM.ActiveConnectionState.ACTIVATED:
        return None
    if device.get_device_type() != NM.DeviceType.WIFI:
        return None
    profile = active.get_connection()
    connection = profile.get_setting_connection()
    uplink = client.get_device_by_iface(UPLINK)
    return dict(path=active.get_path(), wifi=device.get_mode() == type(device.get_mode()).AP,
                ap=profile.get_setting_wireless().get_mode() == "ap",
                interface=connection.get_interface_name(),
                permissions=connection.get_property("permissions"),
                ethernet=bool(uplink and uplink.get_device_type() == NM.DeviceType.ETHERNET),
                shared=profile.get_setting_ip4_config().get_method() == "shared")


def approved(network):
    return (network and network["wifi"] and network["ap"] and network["shared"]
            and network["ethernet"] and network["interface"] == WIFI
            and network["permissions"] == ["user:" + pwd.getpwuid(UID).pw_name + ":"])


def subnet():
    route = run("/usr/bin/ip", "-4", "route", "get", "1.1.1.1").stdout.split()
    if route[route.index("dev") + 1] != UPLINK:
        raise ValueError("unapproved upstream")
    rows = run("/usr/bin/ip", "-4", "-o", "addr", "show", "dev", WIFI,
               "scope", "global").stdout.splitlines()
    if len(rows) != 1:
        raise ValueError("ambiguous hotspot address")
    return rows[0].split()[3]


def rules(address):
    addr = ipaddress.IPv4Interface(address)
    if addr.network.prefixlen != 24 or not addr.network.subnet_of(ipaddress.IPv4Network("10.42.0.0/16")):
        raise ValueError("unexpected NetworkManager shared subnet")
    src = str(addr.network)
    base = ["INPUT", "-i", WIFI]
    dhcp = base + ["-p", "udp", "--sport", "68", "--dport", "67"]
    yield dhcp + ["-s", "0.0.0.0/32", "-d", "255.255.255.255/32"]
    yield dhcp + ["-s", src]
    for proto in ("udp", "tcp"):
        yield base + ["-p", proto, "--dport", "53", "-s", src, "-d", str(addr.ip)]
    yield ["FORWARD", "-i", WIFI, "-o", UPLINK, "-s", src]


def firewall(action, rule):
    return run("/usr/bin/iptables", "-w", "2", action, *rule, "-m", "comment",
               "--comment", "omaspot-" + UUID, "-j", "ACCEPT", check=False).returncode


def publish(path, text):
    tmp = path.with_suffix(".new")
    tmp.write_text(text + "\n")
    tmp.replace(path)


def cleanup(directory):
    (directory / "ready").unlink(missing_ok=True)
    state = directory / "address"
    if not state.exists():
        return
    failed = False
    for rule in rules(state.read_text().strip()):
        rc = firewall("-C", rule)
        if rc != 1 and (rc != 0 or firewall("-D", rule) != 0):
            failed = True
    if failed:
        raise RuntimeError("incomplete firewall cleanup, retained retry record")
    state.unlink()


def handle(action, directory):
    if action == "--retire":
        cleanup(directory)
        return
    if action == "down":
        # A delayed down must not tear down a newer activation.
        try:
            current = live()
        except Exception:
            current = None
        ready = directory / "ready"
        if not (approved(current) and ready.exists()
                and ready.read_text().strip() == UUID + " " + current["path"]):
            cleanup(directory)
        return

    cleanup(directory)
    network = live()
    if not approved(network):
        raise RuntimeError("unapproved hotspot activation")
    address = subnet()
    entries = list(rules(address))
    # Journal before inserting anything. A subsequent event can recover
    # even if this process is killed partway through the transaction.
    publish(directory / "address", address)
    try:
        for rule in entries:
            if firewall("-I", rule):
                raise RuntimeError("could not install hotspot rules")
        current = live()
        if current != network or subnet() != address:
            raise RuntimeError("activation changed during firewall setup")
        publish(directory / "ready", UUID + " " + network["path"])
    except Exception:
        cleanup(directory)
        raise


if __name__ == "__main__":
    # Serialize dispatched events with install/remove. The installer already
    # holds this lock while asking the old helper to retire its own rules.
    if action != "--retire":
        parent = os.open(Path(__file__).parent, os.O_DIRECTORY | os.O_RDONLY)
        fcntl.flock(parent, fcntl.LOCK_EX)
        if not Path(__file__).exists() or ("APPROVAL = " + repr(APPROVAL)) not in Path(__file__).read_text().splitlines():
            sys.exit(0)
    directory = Path("/run") / f"omaspot-{UID}"
    os.umask(0o022)
    directory.mkdir(mode=0o755, exist_ok=True)
    if directory.is_symlink() or directory.stat().st_uid or directory.stat().st_mode & 0o022:
        sys.exit("unsafe dispatcher state directory")
    handle(action, directory)
    if action == "--retire":
        directory.rmdir()
