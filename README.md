![Omaspot — an Omarchy bar plugin for a mobile Wi-Fi hotspot, shown beside its flyout with a QR code, connected devices and network settings](assets/banner.png)

# Omaspot

An Omarchy bar plugin for turning a Wi-Fi hotspot on and off from the bar.
It drives [NetworkManager](https://networkmanager.dev) directly — one
user-owned AP profile, activated and deactivated like any other connection —
and follows the Omarchy shell's theme.

> **Prototype branch (`nm-backend`):** this branch replaces the `create_ap`
> backend from `main` with a NetworkManager one behind the same panel
> protocol. It is promoted to `main` only if it matches create_ap's speeds
> and behaviour in on-device tests; otherwise the branch is dropped and
> `main` stays on create_ap.

## Features

- One-click hotspot toggle from the bar
- A bar icon that shows off, starting and broadcasting at a glance, with a
  bead for each connected device
- QR code to join and a list of connected devices while the hotspot is on
- Optional automatic turn-off after 15 or 30 minutes with no device connected
- Auto-detected Wi-Fi card and internet source
- 2.4 GHz or 5 GHz, with automatic or manual channel
- Shares a Wi-Fi connection over Wi-Fi from the same card
- Plain-language errors with a next step, and **Copy log** for a full
  diagnostic report
- The hotspot is owned by NetworkManager, so it survives shell reloads and
  stops cleanly at logout, suspend and shutdown

## Requirements

Omaspot needs NetworkManager (already part of Omarchy), `dnsmasq` for the
shared-mode DHCP/DNS, and `python-gobject` (the NetworkManager bindings the
backend uses to create its profile without exposing the passphrase):

```sh
yay -S --needed dnsmasq python-gobject
```

If any are missing, the panel shows the install command in place of the
hotspot controls. Select **Re-check** after installing; no restart is needed.

## Install

```sh
omarchy plugin add https://github.com/DeV-433/Omaspot.git --enable --yes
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

Most Wi-Fi cards can only host a hotspot on the channel of the network they're
connected to. On **Auto**, Omaspot follows that network's band and channel and
shows the ones in use. A manual channel only works if it matches.

NetworkManager's shared mode always shares through the **default route**.
If the internet source is set to something that is not the default route,
Omaspot refuses to start and says so, rather than sharing the wrong
connection. Set the source to Auto in that case.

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

### Device list

Connected devices are read from the kernel's station table, with addresses
from the neighbour table. The “recently seen” entries and device names come
from NetworkManager's dnsmasq leases when they are readable; on a stock Arch
install that directory is root-only, so the list may only show currently
connected devices, without names.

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

## License

MIT. See [LICENSE](LICENSE).
