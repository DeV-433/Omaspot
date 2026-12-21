#!/bin/bash
# Run the real shell translation bindings without changing the desktop locale.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -r -- "$tmp"' EXIT
ln -s "$OMARCHY_PATH/shell/Commons" "$tmp/Commons"
cp -r i18n "$tmp/"
export OMARCHY_LANGUAGE_FILE="$tmp/language"
echo en > "$OMARCHY_LANGUAGE_FILE"
cat > "$tmp/shell.qml" <<'QML'
import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons as Commons

ShellRoot {
  id: test
  Commons.Translations { id: catalog; directory: Qt.resolvedUrl("i18n") }
  readonly property string caption: catalog.t("ui.network")
  readonly property string setup: catalog.t("integration.setup").arg("wlan0/eth0")
  readonly property string renewal: catalog.t("integration.renew").arg("wlan0/eth0")
  FileView { id: language; path: Quickshell.env("OMARCHY_LANGUAGE_FILE") }
  Item {
    id: panel
    LayoutMirroring.enabled: Commons.I18n.rightToLeft
    LayoutMirroring.childrenInherit: true
    width: 120
    Item { id: label; width: 20; anchors.left: parent.left }
  }
  Timer {
    running: true
    repeat: true
    interval: 100
    property int step: 0
    onTriggered: {
      const locales = ["en", "hi", "ar", "en"]
      const code = locales[step]
      if (catalog.language !== code || label.x !== (code === "ar" ? 100 : 0)) return
      const localized = code === "en" ? catalog.englishStrings : catalog.languageStrings
      if (test.caption !== localized["ui.network"] ||
          test.setup !== localized["integration.setup"].arg("wlan0/eth0") ||
          test.renewal !== localized["integration.renew"].arg("wlan0/eth0")) return
      if ("reduceMotionOverride" in Commons.Style) Commons.Style.reduceMotionOverride = true
      else Commons.Style.reduceMotion = true
      if (Commons.Style.duration(180) !== 0) throw Error("Motion still enabled")
      if (++step === locales.length) { console.log("LOCALES_OK"); Qt.quit() }
      else language.setText(locales[step])
    }
  }
}
QML
QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software timeout 10 quickshell -p "$tmp" --no-color >"$tmp/log" 2>&1 || { cat "$tmp/log"; exit 1; }
grep LOCALES_OK "$tmp/log" || { cat "$tmp/log"; exit 1; }
