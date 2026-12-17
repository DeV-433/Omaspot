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
- Shares the default-route connection (ethernet or Wi-Fi) via NetworkManager shared mode
- Plain-language errors with a next step, and **Copy log** for a full
  diagnostic report
- The hotspot is owned by NetworkManager, so it survives shell reloads and
  stops cleanly at logout and shutdown

## Requirements

Omaspot needs NetworkManager (already part of Omarchy), `dnsmasq` for the
shared-mode DHCP/DNS, and `python-gobject` (the NetworkManager bindings the
backend uses to create its profile without exposing the passphrase):

```sh
yay -S --needed dnsmasq python-gobject
```

If any are missing, starting the hotspot fails with a plain-language error
naming the package to install.

## Install

```sh
omarchy plugin add https://github.com/DeV-433/Omaspot.git --enable --yes
```

To remove:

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

A fresh install starts with the name `Omaspot` and the key `omaspot123`.
**Change the key before sharing the network.** Settings are saved per user in
`~/.local/state/omarchy/settings/io.github.devanshu.omaspot.json`, outside the
plugin folder.

### Sharing Wi-Fi over Wi-Fi

NetworkManager's shared mode always shares through the **default route**.
If the internet source is set to something that is not the default route,
Omaspot refuses to start and says so, rather than sharing the wrong
connection. Set the source to Auto in that case.

One hardware caveat: on some Wi-Fi cards (tested: Intel) NetworkManager
cannot run a station and an access point on the same radio at once — its
supplicant refuses to start the AP while a station connection exists.

- Sharing the Wi-Fi connection itself (laptop on a router Wi-Fi, hotspot
  shares it) is therefore **not supported** on such cards. Omaspot refuses
  up front with an explanation. (`create_ap` handled this through a
  virtual interface; NetworkManager's AP path does not on this hardware.)
- With ethernet plugged in, Omaspot disconnects the station Wi-Fi first
  and then starts the hotspot. Your router-Wi-Fi connection comes back
  when the hotspot stops and Wi-Fi reconnects.

### Firewall (UFW)

NetworkManager's shared mode expects a firewalld-style trusted interface,
but Omarchy enables UFW with a default-deny incoming policy — which
silently blocks the DHCP/DNS traffic hotspot devices need (the phone
associates, then fails to connect). The first start therefore asks for
your password **once per Wi-Fi/upstream pair** to add narrow UFW rules
(DHCP and DNS in on the hotspot interface, forwarding out the upstream).
The rules persist across reboots and are left in place when the hotspot
stops; remove them any time with `sudo ufw delete` (see `sudo ufw status
numbered`).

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
passes it on stdin, never on a command line. Nothing is kept in `/tmp`. To
remove the profile entirely: `nmcli connection delete id 'Omaspot hotspot'`.

## Development

```sh
omarchy plugin validate .
bash -n backend/omaspotctl
python3 -m py_compile backend/nm-add-profile.py
backend/omaspotctl doctor   # check dependencies from a terminal
node --test tests/model.test.js   # Model.js parsing/validation checks
```

`Panel.qml` is loaded through a `Loader`; if an edit there doesn't appear in
the running shell, restart it (`omarchy restart shell`) — the hot reload can
keep serving the cached panel component.

## Status checks

Omaspot checks once at startup, when the panel opens and after hotspot actions.
It keeps monitoring an active hotspot for clients and idle shutdown. When the
panel is closed and the hotspot is off, polling stops. Changes to Wi-Fi device state or mode trigger a fresh check through
Quickshell's NetworkManager integration, including when the panel is closed.

## Translations

The interface includes English, Hindi and Arabic. Run `node tests/catalog.cjs`
to check the translations and animation settings, and `bash tests/widget.sh`
on Omarchy to exercise the widget in an isolated preview. Run
`bash tests/language.sh` to verify live language switching and RTL mirroring.

English strings live in `i18n/en.json`. Add a sibling catalog named for an
Omarchy language code. Keep the same keys and numbered placeholders. Missing
entries fall back to English.

## License

MIT. See [LICENSE](LICENSE).
