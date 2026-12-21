"""Minimal private D-Bus peer for the transient firewall integration test."""
import signal
import sys
from gi.repository import Gio, GLib, GLibUnix

name = "org.freedesktop.NetworkManager"
path = "/org/freedesktop/NetworkManager"
active = path + "/ActiveConnection/42"
iface = name + ".Connection.Active"
bus = Gio.bus_get_sync(Gio.BusType.SYSTEM)
loop = GLib.MainLoop()
properties = {
    "ActiveConnections": GLib.Variant("ao", [active]),
    "State": GLib.Variant("u", 2),
    "Uuid": GLib.Variant("s", sys.argv[1]),
}
for obj, interface, fields in [(path, name, ["ActiveConnections"]),
                               (active, iface, ["State", "Uuid"])]:
    xml = '<node><interface name="%s">' % interface
    for field in fields:
        xml += '<property name="%s" type="%s" access="read"/>' % (
            field, properties[field].get_type_string())
    info = Gio.DBusNodeInfo.new_for_xml(xml + "</interface></node>")
    bus.register_object(obj, info.interfaces[0], None,
                        lambda *args: properties[args[4]], None)


def change(obj, interface, key, value):
    properties[key] = value
    bus.emit_signal(None, obj, "org.freedesktop.DBus.Properties", "PropertiesChanged",
                    GLib.Variant("(sa{sv}as)", (interface, {key: value}, [])))
    return False


GLibUnix.signal_add(GLib.PRIORITY_DEFAULT, signal.SIGUSR1, change, active, iface,
                     "State", GLib.Variant("u", 4))
GLibUnix.signal_add(GLib.PRIORITY_DEFAULT, signal.SIGUSR2, change, path, name,
                     "ActiveConnections", GLib.Variant("ao", []))
Gio.bus_own_name_on_connection(bus, name, Gio.BusNameOwnerFlags.NONE,
                               lambda *_: print("ready", flush=True), None)
loop.run()
