![Omaspot — an Omarchy bar plugin for a mobile Wi-Fi hotspot, shown beside its flyout with a QR code, connected devices and network settings](assets/banner.png)

# Omaspot

An Omarchy bar plugin for turning a Wi-Fi hotspot on and off from the bar.
It drives [NetworkManager](https://networkmanager.dev) directly — one
user-owned AP profile, activated and deactivated like any other connection —
and follows the Omarchy shell's theme.

## Features

- One-click hotspot toggle from the bar
- A signal icon with a dash when off, a dot when broadcasting, and one
  vertical bar per connected device, up to three. The flyout shows the
  exact count.
- QR code to join and a list of connected devices while the hotspot is on
- Optional automatic turn-off after 15 or 30 minutes with no device connected
- Auto-detected Wi-Fi card and internet source
- 2.4 GHz or 5 GHz, with automatic or manual channel
- Shares Ethernet via NetworkManager shared mode
- Plain-language errors with a next step, and **Copy log** for a full
  diagnostic report
- The hotspot is owned by NetworkManager, so it survives shell reloads and
  stops cleanly at logout and shutdown

## Requirements

Omaspot needs NetworkManager (already part of Omarchy), `dnsmasq` for the
shared-mode DHCP/DNS, and `python-gobject` (the NetworkManager bindings the
backend uses to create its profile without exposing the passphrase):

```sh
yay -S --needed dnsmasq python-gobject iw iproute2
```

Run `backend/omaspotctl doctor` to check dependencies, including the Python
bindings and, on machines with UFW, `pkexec` and `iptables`.

## Install

On systems with UFW, Omaspot builds a NetworkManager dispatcher during
[first-time firewall setup](#firewall-ufw). See the
[dispatcher report](DISPATCHER-REPORT.md) for test coverage and rollback.

```sh
omarchy plugin add https://github.com/DeV-433/Omaspot.git --enable --yes
```

Stop sharing before uninstalling. For immediate cleanup or before switching
branches, select **Remove firewall integration** in the panel and approve
removal. Disabling Omaspot keeps the helper installed.

If you uninstall directly, the helper checks the standard plugin directory
on NetworkManager events. The first event that detects removal clears its
rules. A later event at least 60 seconds after that observation removes the
helper without another prompt. With no further events it can remain installed.
See the [cleanup limitations](DISPATCHER-REPORT.md#automatic-removal).

```sh
omarchy plugin remove io.github.devanshu.omaspot
```

To update later:

```sh
omarchy plugin update io.github.devanshu.omaspot
```

Omaspot runs inside the Omarchy shell process. As with any plugin, review the
code before installing it from a source you don't trust.

## Use

Click the bar icon to open the panel, adjust the settings if needed, then flip
the switch. Settings are locked while the hotspot is on.

A fresh install uses the name `Omaspot` and generates a random 20-character
key. Upgrades preserve saved keys. If you still use the old default key,
change it before sharing. Settings are saved per user in
`~/.local/state/omarchy/settings/io.github.devanshu.omaspot.json`, outside the
plugin folder.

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

**Install and start** builds the C dispatcher locally as your user with GCC, pkg-config and libnm headers (Arch packages
`base-devel` and `libnm`). The build needs no network access. Setup discards
the temporary build directory and requests administrator approval
for a root-owned NetworkManager hook in
`/etc/NetworkManager/dispatcher.d/90-omaspot-<uid>`. Review the code before
approving. It runs on network events, adding temporary IPv4 rules for DHCP,
DNS and forwarding while the approved hotspot is active.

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

Only currently connected devices are shown, read from the kernel's
station table using `iw`, with addresses from the neighbour table. Device **names**
are resolved using `dig` to ask dnsmasq over DNS (it answers reverse lookups from
its DHCP leases) — dnsmasq is required to see names — and devices that
provide no name fall back to a MAC-suffix label.

## Troubleshooting

### Errors and Copy log

The panel says what failed and what to try next. For start failures, **Copy
log** puts a full diagnostic report on the clipboard — backend output, the
hotspot profile with secrets hidden, and recent NetworkManager journal
lines — ready to paste into an issue. The report is kept in memory only.

### Logging out

Omaspot's profile belongs to your user, so logging out deactivates the
hotspot (and anything still connected to it) cleanly, leaving nothing behind
holding the Wi-Fi card. Log back in and flip the switch to start again.

## Security note

Omaspot creates one NetworkManager connection profile, **Omaspot hotspot**,
restricted to your user (`connection.permissions`). NetworkManager stores
the passphrase in that profile's root-owned file; Omaspot itself only ever
passes it on stdin, never on a command line. The profile UUID is recorded in
`~/.local/state/omarchy/settings/omaspot/profile-uuid`. Omaspot leaves any
older profiles without a recorded UUID alone. To remove an old profile,
verify its UUID with `nmcli connection show` and use
`nmcli connection delete uuid <UUID>`.

## Development

```sh
omarchy plugin validate .
bash -n backend/omaspotctl
python3 -m py_compile backend/nm-add-profile.py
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
installed, `bash tests/render.sh` verifies offscreen QR painting, reopening
and device rows. It also decodes the painted tile when ImageMagick and
ZBar are available. Run
`bash tests/language.sh` to verify live language switching and RTL mirroring.

English strings live in `i18n/en.json`. Add a sibling catalog named for an
Omarchy language code. Keep the same keys and numbered placeholders. Missing
entries fall back to English.

## License

MIT. See [LICENSE](LICENSE).
