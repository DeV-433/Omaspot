![Omaspot — an Omarchy bar plugin for a mobile Wi-Fi hotspot, shown beside its flyout with a QR code, connected devices and network settings](assets/banner.png)

# Omaspot

Share your Ethernet connection as a Wi-Fi hotspot from the Omarchy bar.
Omaspot uses NetworkManager directly and follows your shell theme.

## Features

- Right-click to start sharing with your saved settings.
- Show a QR code so guests can join without typing the password.
- See the connection count on the bar icon and the full device list in the panel.
- Choose 2.4 GHz or 5 GHz and set a channel manually or let NetworkManager pick one.
- Turn the hotspot off automatically after 15 or 30 minutes without a connected device.

## Requirements

You need an Ethernet connection, a Wi-Fi adapter that supports access point
mode and NetworkManager. Omaspot does not share Wi-Fi over Wi-Fi.

Install the hotspot dependencies on Omarchy.

```sh
yay -S --needed dnsmasq python-gobject iw iproute2
```

With UFW installed, [first-time firewall setup](#firewall-ufw) also requires
`base-devel` and `libnm` to build the helper, plus `pkexec`, `iptables` and
`iptables-restore` for installation and firewall management.

Optional packages enable additional features.

| Package | Feature |
| --- | --- |
| `qrencode` | QR codes for joining the hotspot |
| `bind` | Device name lookups with `dig` |
| `wl-clipboard` | **Copy log** and clipboard paste |

## Install

Omarchy plugins run inside the shell process with your user privileges.
Review the source before enabling the plugin.

```sh
omarchy plugin add https://github.com/DeV-433/Omaspot.git --enable
```

To check core dependencies after installation, run the following command.
It does not check the build tools or optional packages.

```sh
~/.config/omarchy/plugins/io.github.devanshu.omaspot/backend/omaspotctl doctor
```

## Use

1. Connect Ethernet and make it the default internet connection.
2. Left-click the bar icon to open the panel. Set the hotspot name and key,
   then turn on the switch. With UFW installed, review the
   [one-time setup](#firewall-ufw) before sharing.
3. Scan the QR code from another device or enter the hotspot name and key.
4. To stop sharing, turn off the switch in the panel. This also unlocks the settings.

The icon shows a dash when off, a dot when broadcasting and one bar per
connected device, up to three. Open the panel for the exact count.

Right-clicking the icon starts the hotspot with your saved settings. It does
nothing while the hotspot is already running.

A fresh install uses the name `Omaspot` and generates a random 20-character
key. Upgrades preserve saved keys. If you still use the old default key,
change it before sharing.

### Internet source

Make Ethernet the default route before starting. Omaspot rejects Wi-Fi
upstreams even with two radios. An explicitly selected source must match
the default route. Auto prefers an idle adapter that supports access point
mode. If only a connected adapter is available, Omaspot disconnects its
station connection before activation. Auto channel respects the chosen band.

### Firewall (UFW)

With UFW installed, your first start from the panel or bar shows a
**One-time hotspot setup** notice. Review the Wi-Fi and Ethernet interfaces.
Cancel leaves the hotspot off. If an update or configuration change requires
fresh approval, the panel offers **Update and start**.

**Install and start** compiles the C dispatcher locally as your user.
The build needs no network access. The dispatcher runs on NetworkManager
events and adds temporary IPv4 rules for DHCP, DNS and forwarding while
the approved hotspot is active.

> [!IMPORTANT]
> Setup and removal ask for administrator approval to run installer code
> from your user-writable plugin directory as root. Setup installs a
> persistent, root-owned executable at
> `/etc/NetworkManager/dispatcher.d/90-omaspot-<uid>`. The checksums do not
> authenticate the publisher. Only approve if you trust the local plugin
> files, including any changes since installation.

Normal starts and stops reuse the approval, including changes to the name,
key, channel or band. A changed interface pair, profile UUID or helper
requires setup again. Changing the pair or UUID reuses the existing binary.
Changes to the C source or setup script trigger a new build and approval.
A build failure leaves the existing installation in place.
The dispatcher expects one IPv4 address on the hotspot adapter in
NetworkManager's automatic 10.42.x.0/24 range.
If NetworkManager disappears without a down event,
rules may remain until a later event on the same adapter, removal or reboot.

Earlier releases added persistent, untagged UFW rules. Omaspot leaves these
alone because their ownership cannot be verified. Review them with
`sudo ufw status numbered` before removing any obsolete entries.

### Joining and automatic turn-off

Open the panel to generate a QR code. If the code is unavailable, check that
`qrencode` is installed and click **Retry QR code**. The hotspot keeps running.

With **Idle off** set to 15 or 30 minutes, the panel shows the time remaining
while the hotspot is empty. Omaspot checks the device list again before
turning off. If it cannot read the list, it resets the idle timer.

### Device list

Omaspot uses `iw` to list connected devices and the neighbour table to find
their IP addresses. When `dig` is available, it asks dnsmasq for device
names. If a lookup fails, the panel shows the last two bytes of the
device's MAC address instead.

## Update

```sh
omarchy plugin update io.github.devanshu.omaspot
```

## Uninstall

Stop sharing first. For immediate cleanup, select **Remove firewall
integration** in the panel and approve removal before uninstalling.
Disabling Omaspot keeps the helper installed.

```sh
omarchy plugin remove io.github.devanshu.omaspot
```

If you uninstall directly, the helper checks the standard plugin directory
on NetworkManager events. The first event that detects removal clears its
rules. A later event at least 60 seconds after that observation removes the
helper without another prompt. With no further events it can remain installed.
See the [cleanup limitations](DISPATCHER-REPORT.md#automatic-removal).

## Troubleshooting

### Errors and Copy log

When **Copy log** appears after a failed start, it copies a diagnostic
report including the hotspot profile with secrets hidden, device details
and recent NetworkManager journal entries. Review network names, addresses
and other identifying details before posting the report publicly.

The panel keeps the assembled report in memory. The backend also writes a
local log at `~/.local/state/omarchy/settings/omaspot/networkmanager.log`.

### Logging out

NetworkManager manages the hotspot independently of the shell, so a shell
reload leaves it running. Logging out of your last active session
deactivates the user-restricted profile.

## Security note

Omaspot saves the hotspot key in plain text in
`~/.local/state/omarchy/settings/io.github.devanshu.omaspot.json` with
owner-only permissions. Treat this file and the QR code as credentials.

Omaspot creates one NetworkManager connection profile, **Omaspot hotspot**,
restricted to your user (`connection.permissions`). NetworkManager stores
the passphrase in that profile's root-owned file. Omaspot passes it to
its backend over standard input. The profile UUID is recorded in
`~/.local/state/omarchy/settings/omaspot/profile-uuid`. Omaspot leaves any
older profiles without a recorded UUID alone. To remove an old profile,
verify its UUID with `nmcli connection show` and use
`nmcli connection delete uuid <UUID>`.

## Development

The lifecycle tests compile the native dispatcher with GCC, pkg-config
and the libnm headers. See the [dispatcher report](DISPATCHER-REPORT.md)
for firewall test coverage and rollback instructions.

```sh
omarchy plugin validate .
bash -n backend/omaspotctl
python3 -m py_compile backend/*.py
backend/omaspotctl doctor   # check dependencies from a terminal
node --test tests/model.test.js
bash tests/backend.test.sh
bash tests/lifecycle.test.sh
python3 tests/profile.test.py   # offline, requires libnm and PyGObject
SANITIZE=1 bash tests/firewall.test.sh  # ASan and UBSan
bash tests/compare-dispatchers.sh       # requires b0b9ce1, 7fa8b34 and sudo -n
bash tests/firewall.test.sh     # isolated namespaces, requires sudo -n, dbus-daemon and nm-dispatcher
bash tests/polling.sh           # Omarchy session, isolated Quickshell and simulated AP
```

`Panel.qml` is loaded through a `Loader`; if an edit there doesn't appear in
the running shell, restart it (`omarchy restart shell`) — the hot reload can
keep serving the cached panel component.

## Status checks

Omaspot checks at startup, on panel open, after hotspot actions and on
Wi-Fi device events. With the panel closed and hotspot off there is no
periodic polling. Changes during a scan queue one follow-up check.

One backend call checks the active profile and connected stations. An open
panel refreshes every 5 seconds while broadcasting and every 10 seconds
while off. The closed bar checks every 10 seconds while broadcasting,
stretching to 15 seconds when empty with idle shutdown disabled.

Only the open panel requests IP addresses and names. It reuses validated
hostnames in memory for up to 60 seconds while both MAC and IP still match.
A missing or incomplete station scan resets the idle grace period.

## Translations

The interface includes English, Hindi and Arabic. Run `node tests/catalog.cjs`
to check the translations and animation settings, and `bash tests/widget.sh`
on Omarchy to exercise the widget in an isolated preview. With `qrencode`
installed, `bash tests/render.sh` verifies offscreen QR painting, panel reopening,
device rows and settings controls. It also decodes the painted tile when
ImageMagick and ZBar are available. Run
`bash tests/language.sh` to verify live language switching and RTL mirroring.

English strings live in `i18n/en.json`. Add a sibling catalog named for an
Omarchy language code. Keep the same keys and numbered placeholders. Missing
entries fall back to English.

## License

MIT. See [LICENSE](LICENSE).
