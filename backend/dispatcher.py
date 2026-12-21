#!/usr/bin/python3 -I
# Omaspot dispatcher v1
"""Installed as a self-contained root-owned NetworkManager dispatcher."""
import os
import sys
import pwd
import time

# Replaced only during installation. No configuration from the user's home.
APPROVAL = None


PLUGIN = "io.github.devanshu.omaspot"
GRACE = 60


def plugin_missing():
    """Only a missing leaf in an accessible plugin directory is evidence."""
    try:
        home = pwd.getpwuid(UID).pw_dir
        if not home.startswith("/"):
            return False
        flags = os.O_PATH | os.O_DIRECTORY | os.O_NOFOLLOW
        fd = os.open("/", flags)
        try:
            for part in home.strip("/").split("/") + [".config", "omarchy", "plugins"]:
                if not part:
                    continue
                child = os.open(part, flags, dir_fd=fd)
                os.close(fd)
                fd = child
            try:
                os.stat(PLUGIN, dir_fd=fd, follow_symlinks=False)
            except FileNotFoundError:
                return True
        finally:
            os.close(fd)
    except (KeyError, OSError):
        pass
    return False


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
    # No timer or resident process. Most events stop here without loading
    # libnm, opening the firewall or creating any files.
    if not action and not plugin_missing() and not os.path.exists(f"/run/omaspot-{UID}/missing"):
        sys.exit(0)

import fcntl
import ipaddress
from pathlib import Path
import subprocess


def run(*args, check=True, data=None):
    return subprocess.run(args, check=check, text=True, input=data, stdout=subprocess.PIPE,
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
    if not profile or not profile.get_setting_wireless() or not profile.get_setting_ip4_config():
        return None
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
    try:
        return run("/usr/bin/iptables", "-w", "2", action, *rule, "-m", "comment",
                   "--comment", "omaspot-" + UUID, "-j", "ACCEPT", check=False).returncode
    except (OSError, subprocess.TimeoutExpired):
        # Keep attempting other deletions and retain the recovery record.
        return 2


def delete_batch(entries):
    # All tokens come from validated installation data and canonical IPv4
    # addresses. Never flush the table or rely on mutable rule numbers.
    commands = ["*filter"]
    for entry in entries:
        commands.append("-D " + " ".join(entry) + " -m comment --comment omaspot-" + UUID + " -j ACCEPT")
    commands.append("COMMIT")
    try:
        return run("/usr/bin/iptables-restore", "--noflush", "-w", "2",
                   data="\n".join(commands) + "\n", check=False).returncode == 0
    except (OSError, subprocess.TimeoutExpired):
        return False


def publish(path, text):
    tmp = path.with_suffix(".new")
    tmp.write_text(text + "\n")
    tmp.replace(path)


def cleanup(directory):
    (directory / "ready").unlink(missing_ok=True)
    state = directory / "address"
    if not state.exists():
        return
    entries = list(rules(state.read_text().strip()))
    if delete_batch(entries):
        state.unlink()
        return
    failed = False
    for rule in entries:
        # One subprocess per rule in the normal case. Only check existence
        # after an ambiguous deletion (e.g. UFW already flushed the rule).
        rc = firewall("-D", rule)
        if rc and (rc != 1 or firewall("-C", rule) != 1):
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
            ready = directory / "ready"
            keep = (approved(current) and ready.exists()
                    and ready.read_text().strip() == UUID + " " + current["path"]
                    and (directory / "address").read_text().strip() == subnet())
        except Exception:
            keep = False
        if not keep:
            cleanup(directory)
        return

    try:
        network = live()
        if not approved(network):
            raise RuntimeError("unapproved hotspot activation")
        address = subnet()
        entries = list(rules(address))
        ready = directory / "ready"
        state = directory / "address"
        # Avoid tearing down a healthy firewall on repeated events.
        if (ready.exists() and state.exists() and state.read_text().strip() == address
                and ready.read_text().strip() == UUID + " " + network["path"]
                and all(firewall("-C", rule) == 0 for rule in entries)):
            # NetworkManager can reuse an object path after restarting.
            # Refresh the acknowledgment even if no rules needed repairs.
            if action == "up":
                publish(ready, UUID + " " + network["path"])
            return
    except Exception:
        cleanup(directory)
        raise

    cleanup(directory)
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


def retire(directory):
    cleanup(directory)
    # An interrupted atomic write can otherwise prevent uninstall forever.
    for name in ("ready.new", "address.new", "missing.new", "missing"):
        (directory / name).unlink(missing_ok=True)
    directory.rmdir()


def installed_here(target):
    if target != Path("/etc/NetworkManager/dispatcher.d") / f"90-omaspot-{UID}":
        return False
    try:
        meta = target.lstat()
        return (meta.st_uid == 0 and not meta.st_mode & 0o022 and not target.is_symlink()
                and target.is_file()
                and "APPROVAL = " + repr(APPROVAL) in target.read_text().splitlines())
    except OSError:
        return False


def dispatch(target, directory):
    if action == "--retire":
        retire(directory)
        return
    missing = directory / "missing"
    if plugin_missing():
        # Stop granting access immediately. Unlink only our exact root-owned
        # script after two observations, separated by a monotonic grace period.
        cleanup(directory)
        now = time.monotonic()
        if not missing.exists():
            publish(missing, str(now))
        elif now - float(missing.read_text()) >= GRACE and plugin_missing():
            retire(directory)
            if installed_here(target):
                target.unlink()
        return
    missing.unlink(missing_ok=True)
    if action:
        handle(action, directory)


if __name__ == "__main__":
    # The installer already holds this lock during explicit retirement.
    target = Path(__file__)
    if action != "--retire":
        parent = os.open(target.parent, os.O_DIRECTORY | os.O_RDONLY)
        fcntl.flock(parent, fcntl.LOCK_EX)
        if not installed_here(target):
            sys.exit(0)
    directory = Path("/run") / f"omaspot-{UID}"
    os.umask(0o022)
    directory.mkdir(mode=0o755, exist_ok=True)
    if directory.is_symlink() or directory.stat().st_uid or directory.stat().st_mode & 0o022:
        sys.exit("unsafe dispatcher state directory")
    dispatch(target, directory)
