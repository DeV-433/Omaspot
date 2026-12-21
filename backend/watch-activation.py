"""Unprivileged Type=notify watcher. systemd owns all firewall operations."""

import os
import socket
import sys

from gi.repository import Gio, GLib

NM = "org.freedesktop.NetworkManager"
ACTIVE = NM + ".Connection.Active"
MANAGER = "/org/freedesktop/NetworkManager"
ACTIVATED = 2


def proxy(path, interface):
    return Gio.DBusProxy.new_for_bus_sync(
        Gio.BusType.SYSTEM, Gio.DBusProxyFlags.DO_NOT_AUTO_START, None,
        NM, path, interface, None,
    )


def main(path, uuid):
    loop = GLib.MainLoop()
    manager = proxy(MANAGER, NM)
    active = proxy(path, ACTIVE)
    owner = manager.get_name_owner()

    def matches():
        # Check identity as well as state. A daemon restart can reuse paths.
        return (owner and manager.get_name_owner() == owner
                and active.get_name_owner() == owner
                and manager.get_cached_property("ActiveConnections") is not None
                and path in manager.get_cached_property("ActiveConnections").unpack()
                and active.get_cached_property("Uuid") == GLib.Variant("s", uuid)
                and active.get_cached_property("State") == GLib.Variant("u", ACTIVATED))

    def changed(*_):
        if not matches():
            loop.quit()

    if not matches():
        sys.exit("Hotspot activation is absent or no longer active")

    # Disconnect Python callbacks before interpreter shutdown. Gio also
    # holds the connection on a worker thread.
    handlers = []
    for obj in (manager, active):
        handlers.append((obj, obj.connect("notify::g-name-owner", changed)))
        handlers.append((obj, obj.connect("g-properties-changed", changed)))
    bus = manager.get_connection()
    handlers.append((bus, bus.connect("closed", lambda *_: loop.quit())))
    try:
        # Only now may systemd execute ExecStartPost. No timeout polling.
        address = os.environ["NOTIFY_SOCKET"]
        if address.startswith("@"):
            address = "\0" + address[1:]
        with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as notify:
            notify.sendto(b"READY=1", address)
        loop.run()
    finally:
        for obj, handler in handlers:
            obj.disconnect(handler)


if __name__ == "__main__":
    main(*sys.argv[1:])
