"""Send a synthetic NetworkManager event to nm-dispatcher on the isolated test bus."""
import sys
from gi.repository import Gio, GLib

action, uuid, device = sys.argv[1:]
V = GLib.Variant
connection = {"connection": {"uuid": V("s", uuid), "id": V("s", "Omaspot hotspot")}}
properties = {"path": V("o", "/org/freedesktop/NetworkManager/Settings/42")}
adapter = {"interface": V("s", device), "ip-interface": V("s", device),
           "type": V("u", 2), "state": V("u", 30 if action == "down" else 100),
           "path": V("o", "/org/freedesktop/NetworkManager/Devices/42")}
args = V("(sa{sa{sv}}a{sv}a{sv}a{sv}a{sv}a{sv}a{sv}a{sv}ssa{sv}a{sv}a{sv}b)",
         (action, connection, properties, adapter, {}, {}, {}, {}, {}, "", "", {}, {}, {}, True))
bus = Gio.bus_get_sync(Gio.BusType.SYSTEM, None)
result = bus.call_sync("org.freedesktop.nm_dispatcher", "/org/freedesktop/nm_dispatcher",
                       "org.freedesktop.nm_dispatcher", "Action", args, None,
                       Gio.DBusCallFlags.NONE, 15000, None)
rows = result.unpack()[0]
if len(rows) != 1 or rows[0][1] != 1:
    sys.exit(str(rows))
