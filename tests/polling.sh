#!/bin/bash
# Run an isolated Quickshell instance with real panel timers and a fake AP.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/backend"
cp -r *.qml Model.js i18n "$tmp/"
for item in "$OMARCHY_PATH"/shell/*; do
  [[ ${item##*/} == shell.qml ]] || ln -s "$item" "$tmp/"
done
sed -i -e 's|Quickshell.env("HOME") + "/.local/state/omarchy/settings"|String(Qt.resolvedUrl(".")).slice(7)|' \
  -e 's/watchDevices = true/watchDevices = false/' "$tmp/Panel.qml"
cat >"$tmp/backend/omaspotctl" <<'MOCK'
#!/bin/bash
cd "$(dirname "$0")/.."
case "$1" in
  generate-key) echo abcdefghijklmnopqrst ;;
  start)
    read -r ssid
    read -r password
    if [[ ! -f no_source ]]; then touch no_source; exit 45; fi
    if [[ ! -f on_wifi ]]; then touch on_wifi; exit 46; fi
    if [[ -f installed && ! -f outdated ]]; then touch active; exit 0; fi
    echo wlan0/eth0
    exit 42 ;;
  start-approved)
    read -r ssid
    read -r password
    [[ $7 == wlan0/eth0 ]] || exit 1
    if [[ -f installed ]]; then echo updated >>approvals; else echo installed >>approvals; fi
    rm -f outdated
    touch installed active ;;
  doctor) if [[ -f installed ]]; then printf 'dispatcher\tinstalled\n'; fi ;;
  stop)
    if [[ -f restarted ]]; then touch outdated; fi
    if [[ -f installed ]]; then touch restarted; fi
    touch setup; rm -f active ;;
  remove-dispatcher)
    echo removed >>approvals
    rm -f installed ;;
  status)
    if [[ -n ${OMASPOT_CLIENT_CACHE:-} ]]; then sleep 0.03; fi
    if [[ ! -e setup ]]; then echo "$2 ${OMASPOT_CLIENT_CACHE:+cached}" >>polls; fi
    if [[ ! -f active ]]; then echo inactive; exit; fi
    printf 'active\twlan0\t0\t\t\t6\t2437\nstations=1\n'
    if [[ $2 == --brief ]]; then
      printf 'aa:bb:cc:dd:ee:ff\t*\t*\tconnected\n'
    else
      printf 'aa:bb:cc:dd:ee:ff\t10.42.0.9\tphone\tconnected\n'
    fi ;;
esac
MOCK
chmod +x "$tmp/backend/omaspotctl"
cat >"$tmp/shell.qml" <<'QML'
import QtQuick
import Quickshell
ShellRoot {
  Loader {
    id: loader
    source: "Panel.qml"
    onLoaded: console.log("PANEL_READY")
  }
  Timer {
    interval: 7500
    running: true
    onTriggered: {
      var p = loader.item
      p.watchDevices = true
      p.wifiSnapshot = "simulated device event"
      verify.start()
    }
  }
  Timer {
    id: verify
    interval: 100
    repeat: true
    property int step: 0
    onTriggered: {
      var p = loader.item
      if (step === 0 && p.connectedCount === 1) {
        p.open()
        step++
      } else if (step === 1 && p.connectedDevices[0].name === "phone") {
        p.refreshStatus()
        p.refreshStatus()
        step++
      } else if (step === 2 && p.connectedCount === 1) {
        verify.interval = 400
        step++
      } else if (step === 3) {
        console.log("CACHE_READY")
        p.stopHotspot()
        step++
        verify.interval = 100
      } else if (step === 4 && p.status === "inactive") {
        p.toggleHotspot()
        step = 45
      } else if (step === 45 && p.errorInfo.title === "No internet connection to share") {
        p.toggleHotspot()
        step = 46
      } else if (step === 46 && p.errorInfo.title === "Ethernet required") {
        if (!p.errorInfo.hint.includes("default internet connection")) throw Error("Missing Ethernet guidance")
        p.close()
        p.quickStart()
        step = 5
      } else if (step === 5 && p.opened && p.approvalPair === "wlan0/eth0") {
        if (p.setupTitle !== "One-time hotspot setup") throw Error("Missing first-time notice")
        p.dismissApproval()
        p.toggleHotspot()
        step++
      } else if (step === 6 && p.confirming) {
        p.acceptApproval()
        step++
      } else if (step === 7 && p.hotspotActive && p.integrationInstalled) {
        p.stopHotspot()
        step++
      } else if (step === 8 && p.status === "inactive") {
        p.toggleHotspot()
        step++
      } else if (step === 9 && p.hotspotActive) {
        p.stopHotspot()
        step++
      } else if (step === 10 && p.status === "inactive") {
        p.close()
        p.quickStart()
        step++
      } else if (step === 11 && p.opened && p.confirming) {
        if (p.setupTitle !== "Hotspot setup needs approval again") throw Error("Missing renewal notice")
        p.acceptApproval()
        step++
      } else if (step === 12 && p.hotspotActive) {
        p.stopHotspot()
        step++
      } else if (step === 13 && p.status === "inactive") {
        p.confirmRemoval = true
        p.acceptApproval()
        step++
      } else if (step === 14 && !p.integrationInstalled) {
        console.log("APPROVAL_FLOW_OK")
        Qt.quit()
      }
    }
  }
}
QML
# Keep the actual popup hidden during the test.
sed -i 's/^    open: root.opened$/    open: false/' "$tmp/Panel.qml"
export QT_QPA_PLATFORM=wayland QT_QUICK_BACKEND=software
export OMARCHY_LANGUAGE_FILE="$tmp/language"
echo en >"$OMARCHY_LANGUAGE_FILE"
timeout 20 quickshell -p "$tmp" --no-color >"$tmp/log" 2>&1 &
runner=$!
sleep 1.5
pid=$(pgrep -P "$runner" -x quickshell)
ticks=$(awk '{print $14+$15}' "/proc/$pid/stat")
sleep 5
echo "Idle Quickshell CPU ticks in 5 seconds: $(( $(awk '{print $14+$15}' "/proc/$pid/stat") - ticks )) at $(getconf CLK_TCK) Hz"
grep -E '^(Rss|Pss):' "/proc/$pid/smaps_rollup"
[[ $(wc -l <"$tmp/polls") == 1 ]]
touch "$tmp/active"
wait "$runner" || { tail -30 "$tmp/log"; exit 1; }
grep CACHE_READY "$tmp/log"
[[ $(grep -c '^--brief' "$tmp/polls") == 2 ]]
[[ $(grep -c '^--snapshot cached' "$tmp/polls") == 2 ]]
grep APPROVAL_FLOW_OK "$tmp/log"
[[ $(cat "$tmp/approvals") == $'installed\nupdated\nremoved' ]]
