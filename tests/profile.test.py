"""Build a real libnm profile offline, substituting only the D-Bus client."""
import io
import os
import pwd
import runpy
import sys
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch

import gi

gi.require_version("NM", "1.0")
from gi.repository import NM, GLib

helper = runpy.run_path(str(Path(__file__).resolve().parents[1] / "backend/nm-add-profile.py"))


class Client:
    @staticmethod
    def new_async(cancel, callback, data):
        GLib.idle_add(callback, None, None, data)

    @staticmethod
    def new_finish(result):
        return Client()

    def add_connection_async(self, connection, save, cancel, callback, data):
        self.connection = connection
        connection.normalize()
        connection.verify()
        connection.verify_secrets()
        GLib.idle_add(callback, self, None, data)

    def add_connection_finish(self, result):
        Client.profile = self.connection
        return self.connection


pinned = "11111111-1111-4111-8111-111111111111"
for band, channel, width in [("bg", 0, "AUTO"), ("a", 36, "80MHZ")]:
    ssid = "Tést📡"
    data = f"{ssid}\nexample123\nwlan0\n{band}\n{channel}\n{width}\n"
    output = io.StringIO()
    with patch.dict(os.environ, OMASPOT_UUID=pinned), patch.object(NM, "Client", Client), patch.object(sys, "stdin", io.StringIO(data)), \
            patch.object(sys, "argv", ["helper", "Omaspot hotspot"]), redirect_stdout(output):
        assert helper["main"]() == 0
    profile = Client.profile
    assert output.getvalue().strip() == profile.get_uuid() == pinned
    assert profile.get_setting_connection().get_property("permissions") == [
        "user:" + pwd.getpwuid(os.getuid()).pw_name + ":"]
    assert profile.get_setting_connection().get_num_permissions() == 1
    assert not profile.get_setting_connection().get_autoconnect()
    radio = profile.get_setting_wireless()
    assert radio.get_ssid().get_data() == ssid.encode()
    assert radio.get_band() == band and radio.get_channel() == channel
    assert radio.get_mode() == "ap"
    assert profile.get_setting_ip4_config().get_method() == "shared"
    assert profile.get_setting_wireless_security().get_psk() == "example123"
print("Offline libnm profile checks passed")
