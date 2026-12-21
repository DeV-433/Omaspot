#!/bin/bash
# Exercise the actual panel content in an offscreen window with test data.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cp -r *.qml Model.js i18n "$tmp/"
for item in "$OMARCHY_PATH"/shell/*; do
  [[ ${item##*/} == shell.qml ]] || ln -s "$item" "$tmp/"
done
mkdir "$tmp/backend"
cat >"$tmp/backend/omaspotctl" <<'MOCK'
#!/bin/bash
case "$1" in
  generate-key) echo abcdefghijklmnopqrst ;;
  status)
    printf 'active\twlan0\t0\t\t\t6\t2437\nstations=3\n'
    for i in 1 2 3; do printf 'aa:bb:cc:dd:ee:0%s\t*\tphone%s\tconnected\n' "$i" "$i"; done ;;
  qr) echo qr >>"$(dirname "$0")/calls"; printf 'demo' | qrencode -t ASCII -m 2 -o - ;;
esac
MOCK
chmod +x "$tmp/backend/omaspotctl"
cat >"$tmp/TestWindow.qml" <<'QML'
import QtQuick
Window {
  property var anchorItem
  property var owner
  property var bar
  property var focusTarget
  property bool open
  property int contentWidth
  property int contentHeight
  function fittedContentWidth(n) { return n }
  function fittedContentHeight(n) { return n }
  width: contentWidth
  transientParent: null
  height: 1000
  visible: open
}
QML
sed -i -e 's|Quickshell.env("HOME") + "/.local/state/omarchy/settings"|String(Qt.resolvedUrl(".")).slice(7)|' \
  -e 's/KeyboardPanel {/TestWindow {/' -e 's/watchDevices = true/watchDevices = false/' \
  -e '/^  property bool settingsLoaded/i\  readonly property int rowCount: deviceList.count\n  readonly property bool painted: qrPaint.paintedOk\n  readonly property bool repainting: qrRepaintTimer.running\n  property int paints: 0\n  function captureQr() { qrPaint.save(Quickshell.env("QR_CAPTURE")) }' \
  -e '/paintedOk = runs.length/a\                root.paints++' "$tmp/Panel.qml"
# Exercise the actual inline controls after the render checks.
sed -i '$d' "$tmp/Panel.qml"
cat >>"$tmp/Panel.qml" <<'QML'
  function verifySettings() {
    const buttons = []
    function collect(item) {
      if (item instanceof Choice) buttons.push(item)
      else for (const child of item.children) collect(child)
    }
    collect(content)
    if (buttons.length !== 7 || buttons.some(b => b.enabled) || ssidField.enabled ||
        replaceFieldText(ssidField, 0, 0, "x")) throw Error("Settings unlocked on active hotspot")
    status = "inactive"
    if (buttons.some(b => !b.enabled || !b.visible || !b.width || !b.height))
      throw Error("Missing settings choice")
    buttons[1].clicked()
    buttons[3].clicked()
    buttons[5].clicked()
    if (band !== "5" || channel !== "149" || !channelField.visible || idleShutdown !== "15" ||
        !buttons[1].selected || !buttons[3].selected || !buttons[5].selected)
      throw Error("Settings selection failed")
    saveTimer.stop()
    if (replaceFieldText(channelField, 0, 3, "abc") || saveTimer.running)
      throw Error("Saved invalid channel")
    replaceFieldText(channelField, 0, 3, "36")
    replaceFieldText(ssidField, 0, ssid.length, "Example")
    replaceFieldText(passwordField, 0, password.length, "example-key")
    if (channel !== "36" || ssid !== "Example" || password !== "example-key" ||
        !passwordField.password || !saveTimer.running) throw Error("Field edit failed")
    buttons[0].clicked()
    buttons[2].clicked()
    buttons[6].clicked()
    if (channel !== "1" || channelField.visible || idleShutdown !== "30") throw Error("Reset failed")
    buttons[4].clicked()
    if (idleShutdown !== "off") throw Error("Idle shutdown still on")
  }
}
QML
cat >"$tmp/shell.qml" <<'QML'
import QtQuick
import Quickshell
ShellRoot {
  Loader { id: loader; source: "Panel.qml" }
  Timer {
    running: true
    repeat: true
    interval: 100
    property int step: 0
    property int paints: 0
    onTriggered: {
      const p = loader.item
      if (!p || !p.settingsLoaded || p.connectedCount !== 3) return
      if (step === 0 && !p.rowCount && !p.paints) {
        p.open()
        step++
      } else if (step === 1 && p.rowCount === 3 && p.painted && !p.repainting) {
        paints = p.paints
        interval = 600
        step++
      } else if (step === 2 && p.paints === paints) {
        p.captureQr()
        p.close()
        step++
      } else if (step === 3 && !p.rowCount && !p.repainting && !p.painted) {
        p.open()
        step++
      } else if (step === 4 && p.painted && p.paints > paints && p.rowCount === 3 && !p.repainting) {
        p.verifySettings()
        console.log("RENDER_OK", p.paints)
        Qt.quit()
      }
    }
  }
}
QML
export QR_CAPTURE="$tmp/qr.png" QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software
timeout 10 quickshell -p "$tmp" --no-color >"$tmp/log" 2>&1 || { tail -30 "$tmp/log"; exit 1; }
grep RENDER_OK "$tmp/log"
[[ $(wc -l <"$tmp/backend/calls") == 1 ]]
if command -v zbarimg >/dev/null && command -v magick >/dev/null; then
  magick "$QR_CAPTURE" -background white -alpha remove "$tmp/tile.png"
  [[ $(zbarimg --quiet --raw "$tmp/tile.png") == demo ]]
  echo "Rendered QR decoded"
fi
