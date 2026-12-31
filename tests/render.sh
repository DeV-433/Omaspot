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
  id: testWindow
  property var anchorItem
  property var owner
  property var bar
  property var focusTarget
  property bool open
  property int contentWidth
  property int contentHeight
  property Component content: null
  property bool contentRequested: false
  readonly property Item loadedContent: contentLoader.item
  readonly property real loadedContentHeight: contentLoader.item ? contentLoader.item.implicitHeight : 0
  function fittedContentWidth(n) { return n }
  function fittedContentHeight(n) { return n }
  onOpenChanged: if (open && content) contentRequested = true
  width: contentWidth
  transientParent: null
  height: 1000
  visible: open
  Loader {
    id: contentLoader
    anchors.fill: parent
    focus: true
    active: !!testWindow.content && (testWindow.open || testWindow.contentRequested)
    sourceComponent: testWindow.content
  }
}
QML
sed -i -e 's|Quickshell.env("HOME") + "/.local/state/omarchy/settings"|String(Qt.resolvedUrl(".")).slice(7)|' \
  -e 's/KeyboardPanel {/TestWindow {/' -e 's/watchDevices = true/watchDevices = false/' \
  -e '/^  property bool settingsLoaded/i\  readonly property bool contentBuilt: !!panel.loadedContent\n  readonly property int rowCount: panel.loadedContent ? panel.loadedContent.deviceList.count : 0\n  readonly property bool painted: panel.loadedContent ? panel.loadedContent.qrPaint.paintedOk : false\n  readonly property bool repainting: panel.loadedContent ? panel.loadedContent.qrRepaintTimer.running : false\n  property int paints: 0\n  function captureQr() { panel.loadedContent.qrPaint.save(Quickshell.env("QR_CAPTURE")) }' \
  -e '/paintedOk = runs.length/a\                root.paints++' "$tmp/Panel.qml"
# Exercise the actual inline controls after the render checks.
sed -i '$d' "$tmp/Panel.qml"
cat >>"$tmp/Panel.qml" <<'QML'
  function verifySettings() {
    const ui = panel.loadedContent
    if (!ui) throw Error("Lazy content not loaded")
    const buttons = []
    function collect(item) {
      if (item instanceof Choice) buttons.push(item)
      else for (const child of item.children) collect(child)
    }
    collect(ui.contentColumn)
    if (buttons.length !== 7 || buttons.some(b => b.enabled) || ui.ssidField.enabled ||
        replaceFieldText(ui.ssidField, 0, 0, "x")) throw Error("Settings unlocked on active hotspot")
    const colors = Commons.Color
    const saved = colors.shellValues
    // Exercise an inverted popup while locked and again when editing.
    colors.shellValues = { "bar.text": "#fff6e4", "popups.text": "#002731", "popups.background": "#fff6e4" }
    Style.applyShellValues(colors.shellValues)
    if (String(foreground) !== "#002731" || contrast(ui.ssidField.color, surface) < 4.5)
      throw Error("Locked settings lost popup contrast")
    status = "inactive"
    if (buttons.some(b => !b.enabled || !b.visible || !b.width || !b.height))
      throw Error("Missing settings choice")
    buttons[1].clicked()
    buttons[3].clicked()
    buttons[5].clicked()
    if (band !== "5" || channel !== "149" || !ui.channelField.visible || idleShutdown !== "15" ||
        !buttons[1].chosen || !buttons[3].chosen || !buttons[5].chosen)
      throw Error("Settings selection failed")
    if (buttons.some(b => String(b.foreground) !== "#002731" || b.selected !== (b.chosen && useSelectedStyle)))
      throw Error("Choice ignored popup colors or selection")
    for (const field of [ui.ssidField, ui.channelField, ui.passwordField]) {
      if (String(field.color) !== "#002731" || contrast(field.placeholderTextColor, surface) < 4.5)
        throw Error("Faint form text")
    }
    // A selected control can have a separate background from the popup.
    colors.shellValues = { "popups.text": "#ffffff", "popups.background": "#101010",
      "controls.selected-color": "#ffffff", "controls.selected-background": "#ffffff",
      "controls.field-background": "#101010", "controls.selection-color": "#ffffff",
      "controls.selection-fill-alpha": "1" }
    Style.applyShellValues(colors.shellValues)
    if (buttons[1].selected || !buttons[1].chosen || !buttons[1].children.some(c => c.visible && c.objectName === "choiceUnderline"))
      throw Error("Missing fallback for unreadable selected choice")
    if (contrast(ui.ssidField.selectedTextColor, ui.ssidField.selectionColor) < 4.5)
      throw Error("Unreadable selected field text")
    if (String(ui.ssidField.color) !== "#ffffff" || contrast(muted, cardSurface) < 4.5)
      throw Error("Controls did not follow the dark popup")
    colors.shellValues = saved
    Style.applyShellValues(saved)
    saveTimer.stop()
    if (replaceFieldText(ui.channelField, 0, 3, "abc") || saveTimer.running)
      throw Error("Saved invalid channel")
    replaceFieldText(ui.channelField, 0, 3, "36")
    replaceFieldText(ui.ssidField, 0, ssid.length, "Example")
    replaceFieldText(ui.passwordField, 0, password.length, "example-key")
    if (channel !== "36" || ssid !== "Example" || password !== "example-key" ||
        !ui.passwordField.password || !saveTimer.running) throw Error("Field edit failed")
    buttons[0].clicked()
    buttons[2].clicked()
    buttons[6].clicked()
    if (channel !== "1" || ui.channelField.visible || idleShutdown !== "30") throw Error("Reset failed")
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
      if (step === 0 && !p.contentBuilt && !p.rowCount && !p.paints) {
        p.open()
        step++
      } else if (step === 1 && p.contentBuilt && p.rowCount === 3 && p.painted && !p.repainting) {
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
