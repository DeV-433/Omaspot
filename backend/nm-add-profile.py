#!/usr/bin/env python3
"""Create Omaspot's user-owned NetworkManager hotspot profile.

Reads six lines from stdin: ssid, password, interface, band ("a"/"bg"),
channel (0 = auto), and channel-width ("AUTO"/"20MHZ"/"40MHZ"/"80MHZ").
The passphrase travels on stdin only, never in argv, so it cannot leak
through /proc/<pid>/cmdline. It is stored by NetworkManager itself
(psk-flags NONE) in the root-owned profile file, restricted to this user
(connection.permissions), so later edits need no admin prompt in an
active session. Prints the new UUID on success; errors go to stderr with any
occurrence of the passphrase redacted.
"""

import os
import pwd
import sys

EXIT_CODE = 0
SECRET = ""


def fail(message):
    if SECRET:
        message = message.replace(SECRET, "[redacted]")
    print("omaspot: %s" % message, file=sys.stderr)
    return 1


def main():
    global EXIT_CODE, SECRET

    if len(sys.argv) != 2:
        print("omaspot: nm-add-profile expects a connection id", file=sys.stderr)
        return 2
    con_id = sys.argv[1]

    lines = sys.stdin.read().split("\n")
    lines += [""] * (6 - len(lines))
    ssid, password, iface, band, channel_text, width = lines[:6]
    SECRET = password
    if not ssid or not password or not iface:
        return fail("missing profile fields on stdin")
    try:
        channel = int(channel_text)
    except ValueError:
        return fail("invalid channel")

    try:
        import gi
        gi.require_version("NM", "1.0")
        gi.require_version("GLib", "2.0")
        from gi.repository import GLib, NM
    except Exception as exc:
        return fail(
            "NetworkManager Python bindings are unavailable (%s). "
            "Install them with: yay -S --needed python-gobject" % exc)

    username = pwd.getpwuid(os.getuid()).pw_name
    loop = GLib.MainLoop()

    def build():
        simple = NM.SimpleConnection()

        conn = NM.SettingConnection(
            id=con_id,
            uuid=os.environ.get("OMASPOT_UUID") or None,
            type="802-11-wireless",
            interface_name=iface,
            autoconnect=False,
        )
        conn.set_property("permissions", ["user:" + username])

        wireless = NM.SettingWireless(
            mode="ap",
            ssid=GLib.Bytes.new(ssid.encode("utf-8")),
            band=band,
            channel=channel,
        )
        if width != "AUTO":
            value = getattr(NM.SettingWirelessChannelWidth, width, None)
            if value is not None:
                wireless.set_property("channel-width", value)

        security = NM.SettingWirelessSecurity(key_mgmt="wpa-psk", psk=password)
        security.set_property("psk-flags", NM.SettingSecretFlags.NONE)
        # Mirror create_ap's plain WPA2-PSK: no SAE-transition AKM and no
        # PMF requirement some clients mishandle. (With PMF left at its
        # default, NM offers SAE, which this phone tolerated at the Wi-Fi
        # layer but the combination was never part of the known-good
        # create_ap behaviour.)
        security.set_property("pmf", NM.SettingWirelessSecurityPmf.DISABLE)

        for setting in (conn, wireless, security,
                        NM.SettingIP4Config(method="shared"),
                        NM.SettingIP6Config(method="ignore")):
            simple.add_setting(setting)
        return simple

    def on_added(client, result, _data):
        global EXIT_CODE
        try:
            remote = client.add_connection_finish(result)
        except Exception as exc:
            EXIT_CODE = fail("failed to add the hotspot profile: %s" % exc)
        else:
            if remote is None:
                EXIT_CODE = fail("NetworkManager did not return the new profile")
            else:
                print(remote.get_uuid())
        loop.quit()

    def on_client(_src, result, _data):
        try:
            client = NM.Client.new_finish(result)
        except Exception as exc:
            global EXIT_CODE
            EXIT_CODE = fail("cannot reach NetworkManager: %s" % exc)
            loop.quit()
            return
        try:
            client.add_connection_async(build(), True, None, on_added, None)
        except Exception as exc:
            EXIT_CODE = fail("failed to add the hotspot profile: %s" % exc)
            loop.quit()

    def on_timeout():
        global EXIT_CODE
        EXIT_CODE = fail("timed out talking to NetworkManager")
        loop.quit()
        return False

    NM.Client.new_async(None, on_client, None)
    GLib.timeout_add_seconds(20, on_timeout)
    loop.run()
    return EXIT_CODE


if __name__ == "__main__":
    sys.exit(main())
