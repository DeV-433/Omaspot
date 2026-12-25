#!/bin/bash
# Exercise bindings without reading real settings or controlling NetworkManager.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -r -- "$tmp"' EXIT
cp -r manifest.json *.qml Model.js i18n backend "$tmp/"
sed -i '/^command_name=/a [[ $command_name == generate-key ]] || exit 1' "$tmp/backend/omaspotctl"
sed -i -e 's|Quickshell.env("HOME") + "/.local/state/omarchy/settings"|String(Qt.resolvedUrl(".")).slice(7)|' \
  -e '/^    watchDevices = true$/d' \
  -e 's/^    stateFile\.path = root\.statePath$/    root.quickStart(); if (root.busy) throw Error("Started before settings loaded"); stateFile.path = root.statePath/' \
  -e '/^  Component.onCompleted: {/,/^  }/s/^    refreshStatus()$/    verify.start()/' \
  -e '$d' "$tmp/Panel.qml"
cat >>"$tmp/Panel.qml" <<'QML'
  Timer {
    id: verify
    interval: 250
    onTriggered: {
      if (!root.settingsLoaded || root.password.length !== 20) throw Error("Missing generated key")
      if (statusTimer.running || statusProc.running) throw Error("Polling while closed and off")
      // A pending activation must not claim success or cause endless idle polling.
      root.applyStatus("pending\n")
      if (root.hotspotActive || !statusTimer.running || statusTimer.interval !== 1000)
        throw Error("Missing transition retry")
      for (let n = 0; n < 3; ++n) root.applyStatus("pending\n")
      if (statusTimer.running || !root.statusError) throw Error("Unbounded pending retry")
      root.applyStatus("inactive\n")
      if (root.statusRetries || root.statusError) throw Error("Recovery did not reset retry state")
      root.watchDevices = true
      root.wifiSnapshot = "test AP"
      if (!networkChanged.running) throw Error("Missed Wi-Fi change")
      networkChanged.stop()
      root.watchDevices = false
      root.status = "active"
      root.scanAvailable = true
      if (statusTimer.interval !== 15000) throw Error("Empty AP fallback")
      root.idleShutdown = "15"
      if (statusTimer.interval !== 10000) throw Error("Idle deadline fallback")
      root.idleShutdown = "off"
      root.ssid = "<img>"
      root.scanAvailable = true
      root.connectedDevices = [{ name: "one", ip: "*" }, { name: "two", ip: "*" }]
      if (!statusTimer.running || statusTimer.interval !== 10000) throw Error("Active hotspot not monitored")
      if (root.heroMeta !== strings.tn("status.connected", 2).arg(Commons.I18n.formatNumber(2)))
        throw Error("Wrong device count")
      if (!root.hostWidget || root.hostWidget.tooltip.indexOf("‹img›") < 0 || root.hostWidget.tooltip.includes("%2"))
        throw Error("Unsafe or incomplete hotspot tooltip")
      if (!Model.startedNotice(strings, "demo", "5", "36").body.includes("demo"))
        throw Error("Missing network details")
      root.statusError = strings.t("error.status")
      if (root.heroMeta !== strings.t("status.unknown") || root.hostWidget.tooltip !== root.heroMeta)
        throw Error("Unknown status shown as active")
      root.status = "inactive"
      if (root.hostWidget.tooltip !== strings.t("status.unknown")) throw Error("Unknown status shown as off")
      root.statusError = ""
      if (!root.settingsLoaded || root.password.length !== 20) throw Error("Missing generated key")
      if (statusTimer.running) throw Error("Polling after shutdown")
    }
  }
}
QML
omarchy agent look plugin "$tmp" --out "$tmp/widget.png"
state="$tmp/io.github.devanshu.omaspot.json"
[[ $(stat -c %a "$state") == 600 ]]
python3 - "$state" <<'PYKEY'
import json, re, sys
assert re.fullmatch("[A-Za-z0-9_-]{20}", json.load(open(sys.argv[1]))["password"])
PYKEY
before=$(sha256sum "$state")
omarchy agent look plugin "$tmp" --out "$tmp/reload.png"
[[ $(sha256sum "$state") == "$before" ]]
