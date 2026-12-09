![Omaspot — an Omarchy bar plugin for a mobile Wi-Fi hotspot, shown beside its flyout with a QR code, connected devices and network settings](assets/banner.png)

# Omaspot

An Omarchy bar plugin for turning a Wi-Fi hotspot on and off without opening
the full `linux-wifi-hotspot` GUI. It drives the same `create_ap` backend and
follows the Omarchy shell's theme.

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
- Recovers on its own from suspend, shutdown and logging out

## Requirements

Omaspot needs
[linux-wifi-hotspot](https://github.com/lakinduakash/linux-wifi-hotspot)
(which provides `create_ap`), `dnsmasq` and `iptables`:

```sh
yay -S --needed linux-wifi-hotspot dnsmasq iptables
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

## Troubleshooting

### Errors and Copy log

The panel says what failed and what to try next. For failures reported by
`create_ap`, **Copy log** puts a full diagnostic report on the clipboard, with
the security key removed, ready to paste into an issue. The report is kept in
memory only.

### Password prompt after logging out

Logging out while the hotspot is on kills `create_ap` before it can clean up,
leaving its `ap0` interface holding the Wi-Fi card until the next restart. The
next start removes it, and that needs your password: Omaspot can run only
`create_ap` as root without asking, and `create_ap` can't remove an interface
it didn't create. The prompt says why it's asking and appears only in this
case, never after a restart or a normal stop.

## Security note

`create_ap` keeps shared state in `/tmp/create_ap.common.conf`. If that folder
exists and isn't owned by root, another local user could abuse it to make
`create_ap` kill processes or change network settings as root. This is an
upstream `create_ap` issue. Omaspot refuses to start or stop the hotspot while
the folder is unsafe and shows how to clear it:

```sh
sudo rm -rf /tmp/create_ap.common.conf
```

## Development

```sh
omarchy plugin validate .
bash -n backend/omaspotctl
backend/omaspotctl doctor   # check dependencies from a terminal
node --test tests/model.test.js   # Model.js parsing/validation checks
```

`Panel.qml` is loaded through a `Loader`; if an edit there doesn't appear in
the running shell, restart it (`omarchy restart shell`) — the hot reload can
keep serving the cached panel component.

## License

MIT. See [LICENSE](LICENSE).
