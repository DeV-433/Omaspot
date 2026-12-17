#!/bin/bash
# Exercise bindings without reading real settings or controlling NetworkManager.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -r -- "$tmp"' EXIT
cp -r manifest.json *.qml Model.js i18n "$tmp/"
sed -i -e 's|Quickshell.env("HOME") + "/.local/state/omarchy/settings"|String(Qt.resolvedUrl(".")).slice(7)|' \
  -e '/^    watchDevices = true$/d' \
  -e '/^    ensureStateDir.running = true$/d' \
  -e '/^  Component.onCompleted: {/,/^  }/s/^    refreshStatus()$/    verify.start()/' \
  -e '$d' "$tmp/Panel.qml"
cat >>"$tmp/Panel.qml" <<'QML'
  Timer {
    id: verify
    interval: 100
    onTriggered: {
      if (statusTimer.running || statusProc.running) throw Error("Polling while closed and off")
      root.watchDevices = true
      root.wifiSnapshot = "test AP"
      if (!networkChanged.running) throw Error("Missed Wi-Fi change")
      networkChanged.stop()
      root.watchDevices = false
      root.status = "active"
      root.ssid = "<img>"
      root.scanAvailable = true
      root.connectedDevices = [{ name: "one", ip: "*" }, { name: "two", ip: "*" }]
      if (!statusTimer.running) throw Error("Active hotspot not monitored")
      if (root.heroMeta !== strings.tn("status.connected", 2).arg(Commons.I18n.formatNumber(2)))
        throw Error("Wrong device count")
      if (!root.hostWidget || root.hostWidget.tooltip.indexOf("‹img›") < 0 || root.hostWidget.tooltip.includes("%2"))
        throw Error("Unsafe or incomplete hotspot tooltip")
      if (!Model.startedNotice(strings, "demo", "5", "36").body.includes("demo"))
        throw Error("Missing network details")
      root.status = "inactive"
      if (statusTimer.running) throw Error("Polling after shutdown")
    }
  }
}
QML
omarchy agent look plugin "$tmp" --out "$tmp/widget.png"
