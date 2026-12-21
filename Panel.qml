import QtQuick
// QtQuick.Controls is only needed for ScrollBar on the devices list. It is
// imported before qs.Ui on purpose: QML resolves an unqualified type name to
// the most recent matching import, so keeping qs.Ui last means Button,
// TextField and ToggleSwitch still resolve to the Omarchy widgets rather than
// the Controls ones.
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import Quickshell.Networking
import qs.Ui
import qs.Commons
import qs.Commons as Commons
import "Model.js" as Model

Panel {
  id: root
  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
    function idleBody(minutes) {
      return tn("notice.idleBody", minutes).arg(Commons.I18n.formatNumber(minutes))
    }
    function channelLabel(channel) { return t("notice.channel").arg(channel) }
    function startedBody(network) { return t("notice.startedBody").arg(network) }
  }
  moduleName: "io.github.devanshu.omaspot"
  manageIpc: false

  property var anchorItem: null
  property var hostWidget: null
  property string status: "inactive"
  property string hotspotInterface: ""
  // What the running AP really uses (empty while off or unknown).
  property string liveBand: ""
  property string liveChannel: ""
  property string statusError: ""
  property int statusRetries: 0
  property string errorMessage: ""
  // Diagnostic report for the error on screen, straight from the backend's
  // output. Kept in memory only: the next error or a shell restart drops it.
  property string errorReport: ""
  property bool logCopied: false
  // A failed start reports through three signals in no fixed order (exit,
  // stdout report, stderr headline); finishStart() waits for all of them.
  property string startReport: ""
  property string startStderr: ""
  property int startExitCode: 0
  property bool startExited: false
  property bool startOutDone: false
  property bool startErrDone: false
  // Same for a stop: its exit and its stderr arrive in no fixed order.
  property string stopStderr: ""
  property int stopExitCode: 0
  property bool stopExited: false
  property bool stopErrDone: false
  // The one error the card shows, most immediate first, already split into
  // title / hint / whether a full log can be copied.
  readonly property string activeError: errorMessage !== "" ? errorMessage : statusError
  readonly property var errorInfo: Model.parseError(activeError)
  readonly property string shownBand: hotspotActive && liveBand !== "" ? liveBand : band
  readonly property string bandLabel: shownBand === "5" ? "5 GHz" : "2.4 GHz"
  // The backend reports currently connected devices only.
  readonly property int connectedCount: connectedDevices.length
  readonly property string heroMeta: statusError !== "" ? strings.t("status.unknown")
    : status === "starting" ? strings.t("ui.starting.progress")
    : status === "stopping" ? strings.t("ui.stopping.progress")
    : hotspotActive && !scanAvailable ? strings.t("ui.on.broadcasting")
    : hotspotActive && connectedCount === 0 ? strings.t("ui.on.ready.to.join")
    : hotspotActive ? strings.tn("status.connected", connectedCount).arg(Commons.I18n.formatNumber(connectedCount))
    : strings.t("status.off")
  readonly property var cardChips: [
    bandLabel,
    hotspotActive && liveChannel !== "" ? strings.t("network.channel").arg(liveChannel)
      : channelMode === "manual" ? strings.t("network.channel").arg(channel) : strings.t("ui.auto.channel"),
    // The internet source, on or off: hotspotInterface is the Wi-Fi adapter
    // hosting the hotspot, which would read as the connection being shared.
    upstream === "auto" ? strings.t("ui.auto.source") : strings.t("network.via").arg(upstream)
  ]
  readonly property real settingsLabelWidth: Style.space(64)
  // The flyout's type runs one step above the kit defaults; the headline a
  // little more. Kit components that take a size get these passed in.
  readonly property int fontStep: 1
  readonly property int fontCaption: Style.font.caption + fontStep
  readonly property int fontBodySmall: Style.font.bodySmall + fontStep
  readonly property int fontBody: Style.font.body + fontStep
  readonly property int fontSubtitle: Style.font.subtitle + fontStep
  readonly property int fontHeadline: Style.font.title + 3
  // Field labels match the kit's Dropdown label; hairline is a quiet rule
  // that does not compete with the theme's (often bright) popup border.
  readonly property color labelColor: Qt.darker(foreground, 1.4)
  readonly property color hairline: Qt.rgba(foreground.r, foreground.g, foreground.b, 0.12)
  // The kit's controls look the same enabled or not, so settings that are
  // locked while the hotspot runs are dimmed to read as locked.
  readonly property real settingsOpacity: settingsEditable ? 1 : 0.72
  property string ssid: "Omaspot"
  property string password: ""
  property string band: "2.4"
  property string channelMode: "auto"
  property string channel: "1"
  property string upstream: "auto"
  // Idle auto-shutdown preset ("off", "15", "30" minutes with no device
  // connected). Panel-side only; the backend protocol is unchanged.
  property string idleShutdown: "off"
  // Epoch-ms of the last clients poll that saw a connected device (the
  // activation time until the first such poll). 0 while off or unknown.
  property real lastDeviceSeenMs: 0
  property var upstreamOptions: [{ value: "auto", label: strings.t("ui.auto.detect") }]
  property bool settingsLoaded: false
  readonly property bool qrReady: qrSize > 0
  // Flat x, y, width triples from Model.parseAsciiQr.
  property var qrRuns: []
  property int qrSize: 0
  property bool passwordVisible: false
  property bool startPending: false
  // Set by a quick start from the bar (right click): announce it once it is up.
  property bool announceStart: false
  property int pendingIdleMinutes: 0
  property var connectedDevices: []
  // True only while the backend reports dnsmasq missing; controls the
  // "names need dnsmasq" hint by the device list. Never gates the hotspot.
  property bool namesNeedDnsmasq: false
  property bool integrationInstalled: false
  property string approvalPair: ""
  readonly property string setupTitle: integrationInstalled
    ? strings.t("integration.renewTitle") : strings.t("integration.setupTitle")
  property bool confirmRemoval: false
  readonly property bool confirming: approvalPair !== "" || confirmRemoval
  property var pasteJob: null
  property var pasteTargetField: null
  property string pasteSnapshot: ""
  property int pasteSnapshotCursor: -1
  property int pasteSnapshotSelectionStart: -1
  property int pasteSnapshotSelectionEnd: -1
  property bool scanAvailable: false
  property int idleMinutesLeft: 0
  property bool qrFailed: false
  // Last text actually written to the settings file, so a save that changes
  // nothing (a status transition, a debounced flush after an immediate one)
  // costs no write and no chmod.
  property string lastSavedText: ""
  // Last raw results, so an unchanged poll result never resets a model.
  property string lastClientsRaw: ""
  property string lastUpstreamOptionsJson: ""
  // The credentials the current QR code was drawn for ("ssid\0password").
  property string qrFor: ""

  readonly property string moduleId: "io.github.devanshu.omaspot"
  readonly property string stateDir: Quickshell.env("HOME") + "/.local/state/omarchy/settings"
  readonly property string statePath: stateDir + "/" + moduleId + ".json"
  readonly property string backendPath: String(Qt.resolvedUrl("backend/omaspotctl")).replace(/^file:\/\//, "")
  readonly property bool busy: status === "starting" || status === "stopping"
  readonly property bool hotspotActive: status === "active"
  readonly property bool settingsEditable: settingsLoaded && !hotspotActive && !busy && !confirming && !removal.running
  readonly property string statusLabel: status === "active" ? strings.t("ui.active")
    : status === "starting" ? strings.t("ui.starting.progress")
    : status === "stopping" ? strings.t("ui.stopping.progress") : strings.t("ui.inactive")
  // The flyout sits on the popup surface, not the bar. The bar's text color can
  // be dark (a transparent bar over a light wallpaper), which vanishes here.
  readonly property color foreground: Commons.Color.popups.text

  function open() {
    root.controller.show()
    Qt.callLater(function() { if (root.opened) keyCatcher.forceActiveFocus() })
  }

  function dismissApproval() {
    approvalPair = ""
    confirmRemoval = false
  }

  function acceptApproval() {
    if (!confirming || busy || hotspotActive) return
    var pair = approvalPair
    var remove = confirmRemoval
    dismissApproval()
    if (remove) removal.running = true
    else startHotspot(pair)
  }

  function close() {
    dismissApproval()
    cancelPendingPaste()
    saveState()
    root.controller.hide()
    passwordVisible = false
  }

  function toggle() { root.opened ? root.close() : root.open() }
  function closeForPopoutSwitch() { root.close() }

  function injectBar() {
    if (hostWidget) root.bar = hostWidget.bar
  }

  function loadState(raw) {
    var state = Model.parseState(raw)
    ssid = state.ssid
    password = state.password
    band = state.band
    channelMode = state.channelMode
    channel = state.channel
    upstream = state.upstream
    idleShutdown = state.idleShutdown
    lastSavedText = stateText()
    if (password === "") {
      generateKey.running = true
    } else {
      settingsLoaded = true
      scheduleQr()
    }
    if (upstreamOptions.length === 1 && upstream !== "auto")
      upstreamOptions = [{ value: "auto", label: strings.t("ui.auto.detect") }, { value: upstream, label: strings.t("network.saved").arg(upstream) }]
  }

  function stateText() {
    return JSON.stringify({
      ssid: ssid,
      password: password,
      band: band,
      channelMode: channelMode,
      channel: channel,
      upstream: upstream,
      idleShutdown: idleShutdown
    }, null, 2) + "\n"
  }

  // Immediate save, for the moments that must not wait (starting, stopping, a
  // status transition, closing the panel). A no-op when nothing changed.
  function saveState() {
    if (!settingsLoaded) return
    saveTimer.stop()
    var text = stateText()
    if (text === lastSavedText) return
    lastSavedText = text
    stateFile.setText(text)
  }

  // Typing and button presses land here: a burst of keystrokes becomes one
  // write (and one chmod) instead of one per character.
  function requestSaveState() {
    if (settingsLoaded) saveTimer.restart()
  }

  // report: the backend's diagnostic report for this error, if it sent one.
  function showError(message, report) {
    var clean = String(message || "").replace(/^omaspot:\s*/i, "").trim()
    if (clean === "") clean = strings.t("ui.the.hotspot.operation.failed")
    var info = Model.parseError(clean)
    errorMessage = clean
    errorReport = String(report || "").trim()
    logCopied = false
    // The banner already says it while the flyout is open; a desktop
    // notification is only for errors that happen out of sight.
    if (!root.opened) {
      var notice = Model.errorNotice(strings, info.title, info.hint, errorReport !== "")
      root.notify(notice.summary, notice.body, "\u{f0028}", 15000, "normal")
    }
    // An error with a log stays until dismissed or the next action, so it is
    // still there to copy when the panel is opened later in this session.
    if (errorReport !== "") errorTimer.stop()
    else errorTimer.restart()
  }

  // Omarchy's notifications draw the omarchy-glyph hint, tinted by the theme,
  // in the icon slot; without it the card falls back to the letter "O".
  // Errors use the same alert glyph as the flyout banner.
  function notify(summary, body, glyph, expireMs, urgency) {
    notifyProc.command = ["notify-send", "--expire-time=" + expireMs, "--urgency=" + urgency,
      "--app-name=Omaspot", "--hint=string:omarchy-glyph:" + glyph, "--", Model.displayText(summary), Model.displayText(body)]
    notifyProc.running = true
  }

  function clearError() {
    errorMessage = ""
    statusError = ""
    errorReport = ""
    logCopied = false
  }

  // Passed as an argument, not through a shell, so the report is never
  // re-parsed; "--" keeps a leading dash from reading as an option.
  function copyErrorLog() {
    if (errorReport === "") return
    Quickshell.execDetached(["wl-copy", "--", errorReport])
    logCopied = true
    logCopiedTimer.restart()
  }

  function finishStart(force) {
    if (!startExited) return
    if (!force && !(startOutDone && startErrDone)) return
    startExited = false
    startFinishTimer.stop()
    if (startExitCode === 42 && /^[A-Za-z0-9_.-]{1,15}\/[A-Za-z0-9_.-]{1,15}$/.test(startReport)) {
      if (hotspotActive) return
      approvalPair = startReport
      if (!opened) open()
      return
    }
    showError(startExitCode === 45 ? strings.t("error.noSource")
      : startExitCode === 46 ? strings.t("error.ethernet")
      : startStderr !== "" ? startStderr
      : startExitCode === 126 ? strings.t("error.backend") : strings.t("error.start"),
      startReport)
  }

  function finishStop(force) {
    if (!stopExited) return
    if (!force && !stopErrDone) return
    stopExited = false
    stopFinishTimer.stop()
    if (stopExitCode !== 0)
      showError(stopStderr !== "" ? stopStderr
        : stopExitCode === 126 ? strings.t("error.backend") : strings.t("error.stop"))
  }

  function refreshStatus() {
    if (startPending || stopProc.running) return
    if (statusProc.running) {
      statusProc.refreshQueued = true
      return
    }
    statusProc.obsolete = false
    statusProc.refreshQueued = false
    statusProc.scanStarted = Date.now()
    statusProc.brief = !opened
    // A cache hit must never extend the original one-minute window.
    var useCache = opened && scanAvailable && lastClientsRaw.length < 65536
      && statusProc.scanStarted < statusProc.cacheUntil
    statusProc.environment = { OMASPOT_CLIENT_CACHE: useCache ? lastClientsRaw : "" }
    if (!useCache) statusProc.cacheUntil = opened ? statusProc.scanStarted + 60000 : 0
    statusProc.running = true
  }

  function refreshInterfaces() {
    if (!interfacesProc.running) interfacesProc.running = true
  }

  function refreshDnsmasqCheck() {
    if (!dnsmasqCheckProc.running) dnsmasqCheckProc.running = true
  }

  function applyDnsmasqCheck(raw) {
    namesNeedDnsmasq = Model.dnsmasqMissing(raw)
    integrationInstalled = String(raw).includes("dispatcher\tinstalled")
  }

  function applyClients(raw) {
    var clients = raw === lastClientsRaw && scanAvailable ? connectedDevices : Model.parseSnapshot(raw)
    scanAvailable = clients !== null
    if (!scanAvailable) statusProc.cacheUntil = 0
    if (raw !== lastClientsRaw) {
      lastClientsRaw = raw
      connectedDevices = clients || []
    }
    // Decide only after this scan completes. A device joining at the deadline
    // wins, and lost visibility starts a fresh grace period.
    if (!scanAvailable || connectedCount > 0) lastDeviceSeenMs = Date.now()
    if (!scanAvailable || connectedCount > 0 || idleShutdown === "off") return
    var elapsed = Math.max(0, statusProc.scanStarted - lastDeviceSeenMs)
    idleMinutesLeft = Math.ceil(Number(idleShutdown) - elapsed / 60000)
    if (idleMinutesLeft <= 0) {
      // Avoid repeated immediate stop attempts if NetworkManager refuses.
      lastDeviceSeenMs = Date.now()
      idleShutdownStop()
    }
  }

  function refreshAll() {
    refreshStatus()
    refreshInterfaces()
    refreshDnsmasqCheck()
  }

  function applyStatus(raw) {
    // A poll started before an action cannot confirm its outcome.
    if (statusProc.obsolete || startPending || stopProc.running) return
    var result = Model.parseStatus(raw)
    if (result.state === "unknown") {
      // A transition can outlast the process that requested it. Retry briefly
      // even with the panel closed, then use the normal event-driven cadence.
      statusRetries = Math.min(statusRetries + 1, 4)
      if (result.pending && statusRetries < 4) return
      if (statusError === "" && busy && !opened) {
        var message = status === "starting" ? strings.t("notice.startUnknown") : strings.t("notice.stopUnknown")
        root.notify(message, strings.t("error.networkManager"),
          "\u{f0028}", 15000, "normal")
      }
      if (hotspotActive) applyClients("")
      statusError = strings.t("error.status")
      return
    }
    statusRetries = 0
    statusError = ""
    var previous = status
    if (result.state === "inactive") announceStart = false
    if (previous === "stopping" && result.state === "active" && !result.reason)
      showError(strings.t("error.stillActive"))
    if (pendingIdleMinutes > 0) {
      if (result.state === "inactive" && !result.shutdown && !result.reason && !opened) {
        var stopped = Model.idleStopNotice(strings, pendingIdleMinutes)
        root.notify(stopped.summary, stopped.body, "\u{f0432}", 6000, "low")
      }
      pendingIdleMinutes = 0
    }
    status = result.state
    // Sent only on the poll that noticed the hotspot went away.
    if (result.reason !== "") showError(result.reason, result.report)
    hotspotInterface = result.hotspotInterface
    liveBand = result.liveBand
    liveChannel = result.liveChannel
    if (previous !== status && status === "active") {
      dismissApproval()
      startPending = false
      // Idle grace runs from activation until a device actually joins.
      lastDeviceSeenMs = Date.now()
      if (announceStart) {
        announceStart = false
        var started = Model.startedNotice(strings, ssid, liveBand, liveChannel)
        root.notify(started.summary, started.body, "\u{f043e}", 6000, "low")
      }
      saveState()
      scheduleQr()
    }
    if (status === "active") applyClients(result.snapshot)
    if (status === "inactive" && previous !== status) {
      if (result.reason === "" && !result.shutdown && errorMessage === "" && statusError === "") {
        if (previous === "active") showError(strings.t("error.stopped"))
        if (previous === "starting") showError(strings.t("error.activation"))
      }
      saveState()
      qrFailed = false
      qrRuns = []
      qrSize = 0
      qrFor = ""
      statusProc.cacheUntil = 0
      lastDeviceSeenMs = 0
      scanAvailable = false
      lastClientsRaw = ""
      connectedDevices = []
    }
  }

  property string interfaceSnapshot: ""
  Connections {
    target: strings
    function onStringsChanged() { root.applyInterfaces(root.interfaceSnapshot) }
  }

  function applyInterfaces(raw) {
    interfaceSnapshot = raw
    var parsed = Model.parseInterfaces(raw)
    var options = [{ value: "auto", label: strings.t("ui.auto.detect") }]
    for (var i = 0; i < parsed.length; i++) options.push(parsed[i])
    if (upstream !== "auto") {
      var found = false
      for (var j = 0; j < options.length; j++) {
        if (options[j].value === upstream) found = true
      }
      if (!found) options.push({ value: upstream, label: strings.t("network.unavailable").arg(upstream) })
    }
    var optionsJson = JSON.stringify(options)
    if (optionsJson === lastUpstreamOptionsJson) return
    lastUpstreamOptionsJson = optionsJson
    upstreamOptions = options
  }

  function startHotspot(pair) {
    if (!settingsLoaded || removal.running || confirming || busy || hotspotActive) return
    var errors = Model.validate(strings, { ssid: ssid, password: password, band: band, channelMode: channelMode, channel: channel })
    if (errors.length > 0) {
      showError(errors.join(" · "))
      return
    }
    clearError()
    startReport = ""
    startStderr = ""
    startExited = false
    startOutDone = false
    startErrDone = false
    statusProc.obsolete = true
    status = "starting"
    startPending = true
    saveState()
    var args = [backendPath, pair ? "start-approved" : "start", hotspotInterfaceForStart(), upstream, band, channelMode, channel]
    if (pair) args.push(pair)
    startProc.command = args
    startProc.running = true
  }

  function hotspotInterfaceForStart() {
    // Keep adapter discovery in the backend so it can inspect iw at action
    // time instead of guessing a distribution-specific name such as wlan0.
    return hotspotInterface !== "" ? hotspotInterface : "auto"
  }

  function stopHotspot() {
    clearError()
    stopStderr = ""
    stopExited = false
    stopErrDone = false
    statusProc.obsolete = true
    status = "stopping"
    saveState()
    // The backend deactivates its own NetworkManager profile by UUID, so
    // "auto" still stops a hotspot even when the panel's cached interface
    // name is stale.
    stopProc.command = [backendPath, "stop", hotspotInterface !== "" ? hotspotInterface : "auto"]
    stopProc.running = true
  }

  // The idle deadline passed with nobody connected: stop through the usual
  // path and say so once. With the flyout open the switch flipping (and the
  // settings unlocking) is announcement enough.
  function idleShutdownStop() {
    if (!hotspotActive || busy || idleShutdown === "off") return
    pendingIdleMinutes = opened ? 0 : Number(idleShutdown)
    stopHotspot()
  }

  // Right click on the bar icon: turn the hotspot on without opening the
  // flyout. Does nothing while it is already on or on its way up or down.
  function quickStart() {
    if (hotspotActive || busy) return
    startHotspot()
    announceStart = status === "starting"
  }

  function toggleHotspot() {
    if (busy) return
    if (hotspotActive) stopHotspot()
    else startHotspot()
  }

  function scheduleQr() {
    if (opened && hotspotActive && settingsLoaded && !qrReady) qrTimer.restart()
  }

  function generateQr() {
    if (!opened || !hotspotActive || !settingsLoaded || qrProc.running || qrReady) return
    qrFailed = false
    qrFor = ssid + "\0" + password
    qrProc.running = true
  }

  function applyQr(raw) {
    if (!hotspotActive || qrFor !== ssid + "\0" + password) {
      scheduleQr()
      return
    }
    var result = Model.parseAsciiQr(raw)
    qrRuns = result.runs
    qrSize = result.size
    qrFailed = !qrReady
  }

  function setUpstream(value) {
    if (!settingsEditable) return
    upstream = value
    requestSaveState()
  }

  function setIdleShutdown(value) {
    if (!settingsEditable) return
    idleShutdown = value
    requestSaveState()
  }

  function setBand(value) {
    if (!settingsEditable) return
    band = value
    if (!Model.validChannelForBand(band, channel))
      channel = band === "5" ? "149" : "1"
    requestSaveState()
  }

  function setChannelMode(value) {
    if (!settingsEditable) return
    channelMode = value
    requestSaveState()
  }
  function setChannel(value) {
    if (!settingsEditable) return
    channel = value
    requestSaveState()
  }
  function setSsid(value) {
    if (!settingsEditable) return
    ssid = value
    requestSaveState()
  }
  function setPassword(value) {
    if (!settingsEditable) return
    password = value
    requestSaveState()
  }

  function cancelPendingPaste() {
    pasteTargetField = null
    pasteSnapshot = ""
    pasteSnapshotCursor = -1
    pasteSnapshotSelectionStart = -1
    pasteSnapshotSelectionEnd = -1
  }

  function replaceFieldText(field, start, end, insertion) {
    if (!field || !root.opened || !root.settingsEditable) return false
    var isChannel = field === channelField
    var limit = isChannel ? 3 : field === ssidField ? 32 : 63
    var result = Model.replaceTextRange(field.text, start, end, insertion, limit, isChannel)
    if (result === null) return false

    if (field === channelField) {
      if (result.text !== field.text) root.setChannel(result.text)
    } else if (field === ssidField) {
      if (result.text !== field.text) root.setSsid(result.text)
    } else if (field === passwordField) {
      if (result.text !== field.text) root.setPassword(result.text)
    } else return false

    Qt.callLater(function() {
      if (root.opened && root.settingsEditable && field.activeFocus && field.text === result.text) {
        field.cursorPosition = result.cursor
        field.deselect()
      }
    })
    return true
  }

  function handleFieldKey(field, event) {
    var shortcut = (event.modifiers & Qt.ControlModifier) !== 0
    var altShortcut = (event.modifiers & Qt.AltModifier) !== 0
    var metaShortcut = (event.modifiers & Qt.MetaModifier) !== 0
    if (shortcut && !altShortcut && !metaShortcut && event.key === Qt.Key_V) {
      root.beginPaste(field)
      event.accepted = true
      return
    }
    if (event.key === Qt.Key_Insert && (event.modifiers & Qt.ShiftModifier) !== 0) {
      root.beginPaste(field)
      event.accepted = true
      return
    }
    if (shortcut && !altShortcut && !metaShortcut && event.key === Qt.Key_A) {
      field.selectAll()
      event.accepted = true
      return
    }

    var start = field.selectionStart
    var end = field.selectionEnd
    if (start < 0 || end < 0 || start === end) start = end = field.cursorPosition
    else if (start > end) { var swap = start; start = end; end = swap }

    if (event.key === Qt.Key_Backspace) {
      if (start === end && start > 0) {
        start--
        if (start > 0 && field.text.charCodeAt(start) >= 0xdc00 && field.text.charCodeAt(start) <= 0xdfff
            && field.text.charCodeAt(start - 1) >= 0xd800 && field.text.charCodeAt(start - 1) <= 0xdbff)
          start--
      }
      root.replaceFieldText(field, start, end, "")
      event.accepted = true
      return
    }
    if (event.key === Qt.Key_Delete) {
      if (start === end && end < field.text.length) {
        end++
        if (end < field.text.length && field.text.charCodeAt(end - 1) >= 0xd800 && field.text.charCodeAt(end - 1) <= 0xdbff
            && field.text.charCodeAt(end) >= 0xdc00 && field.text.charCodeAt(end) <= 0xdfff)
          end++
      }
      root.replaceFieldText(field, start, end, "")
      event.accepted = true
      return
    }

    var shortcutModifiers = event.modifiers & (Qt.ControlModifier | Qt.MetaModifier | Qt.AltModifier)
    var altGr = shortcutModifiers === (Qt.ControlModifier | Qt.AltModifier)
    var printableModifiers = shortcutModifiers === 0 || altGr
    if (printableModifiers && event.text !== "" && !/[\u0000-\u001f\u007f]/.test(event.text)) {
      root.replaceFieldText(field, start, end, event.text)
      event.accepted = true
    }
  }

  function beginPaste(field) {
    if (!root.opened || !root.settingsEditable || root.pasteJob) return
    var job = pasteJobComponent.createObject(root)
    if (!job) {
      root.showError(strings.t("paste.startFailed"))
      return
    }

    pasteTargetField = field
    pasteSnapshot = field.text
    pasteSnapshotCursor = field.cursorPosition
    pasteSnapshotSelectionStart = field.selectionStart
    pasteSnapshotSelectionEnd = field.selectionEnd
    pasteJob = job
    job.running = true
  }

  function completePaste(job, exitCode, clipboardText) {
    if (job !== root.pasteJob) {
      Qt.callLater(function() { job.destroy() })
      return
    }

    var field = pasteTargetField
    var current = field && root.opened && root.settingsEditable && field.activeFocus
      && field.text === pasteSnapshot && field.cursorPosition === pasteSnapshotCursor
      && field.selectionStart === pasteSnapshotSelectionStart
      && field.selectionEnd === pasteSnapshotSelectionEnd

    root.pasteJob = null
    root.cancelPendingPaste()

    if (current && exitCode !== 0) {
      root.showError(strings.t("paste.failed"))
    } else if (current && clipboardText.length >= 256) {
      root.showError(strings.t("paste.tooLarge"))
    } else if (current && clipboardText !== "") {
      var start = field.selectionStart
      var end = field.selectionEnd
      if (start < 0 || end < 0 || start === end) start = end = field.cursorPosition
      if (!root.replaceFieldText(field, start, end, clipboardText))
        root.showError(strings.t("paste.invalid"))
    }

    Qt.callLater(function() { job.destroy() })
  }

  FileView {
    id: stateFile
    path: ""
    watchChanges: false
    atomicWrites: true
    printErrors: false
    onLoaded: {
      root.loadState(text())
      secureStatePermissionTimer.restart()
    }
    onLoadFailed: root.showError(strings.t("error.settings"))
    onSaved: secureStatePermissionTimer.restart()
    onSaveFailed: {
      // Do not let the write cache suppress the next save attempt.
      root.lastSavedText = ""
      root.showError(strings.t("error.settingsSave"))
    }
  }

  Process {
    id: ensureStateDir
    // Create the file privately before FileView performs its first atomic save.
    command: ["bash", "-c", 'umask 077; mkdir -p -- "$1" && { test -f "$2" || (set -C; printf "{}" >"$2"); }', "omaspot", root.stateDir, root.statePath]
    onExited: function(code) {
      if (code === 0) stateFile.path = root.statePath
      else root.showError(strings.t("error.settings"))
    }
  }

  Process {
    id: generateKey
    command: [root.backendPath, "generate-key"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var key = String(text || "").trim()
        root.settingsLoaded = true
        if (/^[A-Za-z0-9_-]{20}$/.test(key)) {
          root.password = key
          root.saveState()
          root.scheduleQr()
        } else {
          root.showError(strings.t("validation.length"))
        }
      }
    }
  }

  Process {
    id: secureStateFile
    command: ["chmod", "0600", root.statePath]
    onExited: function(code) {
      if (code !== 0 && root.settingsLoaded)
        root.showError(strings.t("error.permissions"))
    }
  }

  Process {
    id: statusProc
    property bool obsolete: false
    property bool refreshQueued: false
    property bool brief: true
    property real scanStarted: 0
    property real cacheUntil: 0
    command: [root.backendPath, "status", brief ? "--brief" : "--snapshot"]
    onExited: if (refreshQueued) Qt.callLater(root.refreshStatus)
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.applyStatus(text) }
  }

  Process {
    id: interfacesProc
    command: [root.backendPath, "interfaces"]
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.applyInterfaces(text) }
  }

  Process {
    id: dnsmasqCheckProc
    command: [root.backendPath, "doctor", "--dnsmasq"]
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.applyDnsmasqCheck(text) }
  }

  Process {
    id: removal
    command: [root.backendPath, "remove-dispatcher"]
    onExited: function(code) {
      if (code !== 0) root.showError(strings.t("integration.failed"))
      root.refreshDnsmasqCheck()
    }
  }

  Process {
    id: startProc
    stdinEnabled: true
    // stdout carries the diagnostic report on failure, stderr the headline.
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.startReport = String(text || "").trim()
        root.startOutDone = true
        root.finishStart(false)
      }
    }
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.startStderr = String(text || "").trim()
        root.startErrDone = true
        root.finishStart(false)
      }
    }
    onStarted: {
      // omaspotctl reads credentials from stdin so they never appear in the
      // process command line or shell history.
      write(root.ssid + "\n")
      write(root.password + "\n")
    }
    onExited: function(code) {
      if (root.opened && code !== 42) root.refreshDnsmasqCheck()
      // A failed quick start is announced by its error, not as a success.
      if (code !== 0) {
        root.announceStart = false
        root.startPending = false
        root.status = "inactive"
        root.startExitCode = code
        root.startExited = true
        root.finishStart(false)
        // Never wait forever on a stream that does not report its end.
        if (root.startExited) startFinishTimer.restart()
      } else if (root.startPending) {
        // Wait for a confirmed active profile before announcing success.
        root.startPending = false
      }
      root.refreshStatus()
    }
  }

  Process {
    id: stopProc
    stdout: StdioCollector { waitForEnd: true }
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.stopStderr = String(text || "").trim()
        root.stopErrDone = true
        root.finishStop(false)
      }
    }
    onExited: function(code) {
      if (code !== 0) {
        root.pendingIdleMinutes = 0
        root.status = "active"
        root.scheduleQr()
      }
      root.stopExitCode = code
      root.stopExited = true
      root.finishStop(false)
      if (root.stopExited) stopFinishTimer.restart()
      root.refreshStatus()
    }
  }

  Process {
    id: qrProc
    command: [root.backendPath, "qr"]
    stdinEnabled: true
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.applyQr(text) }
    stderr: StdioCollector { waitForEnd: true; onStreamFinished: function() {} }
    onStarted: {
      write(root.ssid + "\n")
      write(root.password + "\n")
    }
  }

  Process { id: notifyProc }

  // This process exists only during an explicit paste. Its bounded output is
  // discarded with the process object as soon as the paste finishes.
  Component {
    id: pasteJobComponent
    Process {
      id: pasteJobInstance
      property bool pasteOutputReady: false
      property bool pasteExitReady: false
      property int pasteExitCode: -1
      command: ["bash", "-c", "set -o pipefail; timeout --kill-after=1s 2s wl-paste --no-newline | head -c 256"]
      stdout: StdioCollector {
        id: pasteOutput
        waitForEnd: true
        onStreamFinished: {
          pasteJobInstance.pasteOutputReady = true
          pasteJobInstance.completeWhenReady()
        }
      }
      function completeWhenReady() {
        if (pasteOutputReady && pasteExitReady)
          root.completePaste(pasteJobInstance, pasteExitCode, pasteOutput.text)
      }
      onExited: function(code, exitStatus) {
        pasteJobInstance.pasteExitCode = code
        pasteJobInstance.pasteExitReady = true
        pasteJobInstance.completeWhenReady()
      }
    }
  }

  // Observe the shell's existing NetworkManager objects. Avoid waking for
  // signal strength and scan results. Only the backend identifies our AP.
  property bool watchDevices: false
  property string wifiSnapshot: {
    const devices = Networking.devices ? Networking.devices.values : []
    const states = [Networking.backend, Networking.wifiEnabled]
    for (const device of devices) {
      if (device.type === DeviceType.Wifi)
        states.push(device.name, device.mode, device.state)
    }
    return states.join("|")
  }
  onWifiSnapshotChanged: if (watchDevices) networkChanged.restart()
  Timer {
    id: networkChanged
    interval: 350
    onTriggered: {
      statusProc.cacheUntil = 0
      root.refreshStatus()
    }
  }

  // Changing the interval resets the timer. Opening the panel and finishing
  // a start or stop also refresh immediately, independent of this cadence.
  Timer {
    id: statusTimer
    // Check once on load and after actions. No wakeups while closed and off.
    repeat: true
    readonly property bool retrying: root.statusRetries > 0 && root.statusRetries < 4
    running: root.opened || root.hotspotActive || root.busy || retrying
    // Wi-Fi events trigger an immediate check. Keep a slower fallback for
    // an empty AP, except when monitoring the idle shutdown deadline.
    interval: retrying ? 1000 : root.statusError ? 5000 : root.busy ? 1000
      : root.opened ? (root.hotspotActive ? 5000 : 10000)
      : root.scanAvailable && root.connectedCount === 0 && root.idleShutdown === "off" ? 15000 : 10000
    onTriggered: if (!statusProc.running) root.refreshStatus()
  }
  Timer { id: saveTimer; interval: 400; repeat: false; onTriggered: root.saveState() }
  Timer { id: qrTimer; interval: 220; repeat: false; onTriggered: root.generateQr() }
  // Self-healing repaint: a paint requested before the Canvas/window was
  // ready can be consumed without drawing (observed on the first turn-on
  // after boot), leaving a blank tile until the flyout was reopened.
  // While a ready QR is unpainted, ask again periodically; paintedOk
  // stops the loop as soon as one paint actually draws.
  Timer {
    id: qrRepaintTimer
    interval: 300
    repeat: true
    running: qrPaint.drawable && !qrPaint.paintedOk
    onTriggered: qrPaint.requestPaint()
  }
  Timer {
    id: secureStatePermissionTimer
    interval: 50
    repeat: false
    onTriggered: if (!secureStateFile.running) secureStateFile.running = true
  }
  Timer { id: errorTimer; interval: 8000; repeat: false; onTriggered: root.clearError() }
  Timer { id: logCopiedTimer; interval: 1800; repeat: false; onTriggered: root.logCopied = false }
  Timer { id: startFinishTimer; interval: 1500; repeat: false; onTriggered: root.finishStart(true) }
  Timer { id: stopFinishTimer; interval: 1500; repeat: false; onTriggered: root.finishStop(true) }

  Component.onCompleted: {
    injectBar()
    watchDevices = true
    ensureStateDir.running = true
    refreshStatus()
  }

  onOpenedChanged: if (opened) {
    refreshAll()
    scheduleQr()
  }

  KeyboardPanel {
    id: panel
    anchorItem: root.anchorItem
    owner: root.hostWidget || root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    // A touch wider than the built-in network panel's 380px, for the
    // larger type and the QR card beside its details.
    contentWidth: panel.fittedContentWidth(Style.space(400))
    contentHeight: panel.fittedContentHeight(content.implicitHeight)

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      blocked: ssidField.activeFocus || passwordField.activeFocus || channelField.activeFocus || upstreamDropdown.popupOpen
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
    }

    Column {
      id: content
      width: parent.width
      spacing: Style.space(12)

      // Header: icon, name, live status and the on/off switch. Hand-built in
      // the shape of the kit's PanelHero so the two text lines can share one
      // exact left edge and take the flyout's larger type.
      Item {
        width: parent.width
        height: Math.max(headerIcon.height, headerLabels.implicitHeight, toggleControl.implicitHeight)

        // Align the signal mark with the full two-line heading.
        BarMark {
          id: headerIcon
          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter
          width: Math.round(headerLabels.implicitHeight)
          height: width
          mode: root.hotspotActive ? "on"
            : root.busy ? "busy" : "off"
          clients: root.connectedCount
          ink: root.foreground
          signalColor: Commons.Color.accent
          opacity: root.hotspotActive || root.busy ? 1.0 : 0.85
          flyout: true
          motionEnabled: root.opened
        }

        // Glyphs carry their own left side bearing, larger for a big bold "O"
        // than for small caps, which is what pushed the title right of the
        // status line. Shift the title by the difference so their ink lines up.
        FontMetrics { id: titleMetrics; font: headerTitle.font }
        FontMetrics { id: metaMetrics; font: headerMeta.font }

        Column {
          id: headerLabels
          anchors.left: headerIcon.right
          anchors.leftMargin: Style.space(14)
          anchors.right: toggleControl.left
          anchors.rightMargin: Style.space(12)
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.space(2)

          Text {
            id: headerTitle
            // tightBoundingRect(x) of a single glyph is its left bearing.
            x: Math.round(metaMetrics.tightBoundingRect(headerMeta.text.charAt(0)).x
              - titleMetrics.tightBoundingRect(text.charAt(0)).x)
            width: parent.width - x
            textFormat: Text.PlainText
            text: "OMASPOT"
            color: root.foreground
            elide: Text.ElideRight
            font.family: root.bar ? root.bar.fontFamily : Style.font.family
            font.pixelSize: root.fontHeadline
            font.bold: true
            font.letterSpacing: 0.6
          }
          Text {
            id: headerMeta
            width: parent.width
            textFormat: Text.PlainText
            text: root.heroMeta.toUpperCase()
            color: root.labelColor
            elide: Text.ElideRight
            font.family: root.bar ? root.bar.fontFamily : Style.font.family
            font.pixelSize: root.fontCaption
            font.bold: true
            font.letterSpacing: 1.2
          }
        }

        ToggleSwitch {
          id: toggleControl
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          checked: root.hotspotActive || root.status === "starting"
          busy: root.busy
          enabled: !root.busy && !root.confirming && !removal.running
          foreground: root.foreground
          accent: Commons.Color.accent
          onToggled: root.toggleHotspot()
        }
      }

      Column {
        visible: root.confirming
        width: parent.width
        spacing: Style.space(10)
        Text {
          visible: !root.confirmRemoval
          width: parent.width
          textFormat: Text.PlainText
          wrapMode: Text.Wrap
          font.family: Style.font.family
          font.pixelSize: root.fontBody
          font.bold: true
          color: root.foreground
          text: root.setupTitle
        }
        Text {
          width: parent.width
          textFormat: Text.PlainText
          wrapMode: Text.Wrap
          font.family: Style.font.family
          font.pixelSize: root.fontBody
          color: root.foreground
          text: root.confirmRemoval ? strings.t("integration.removeHint")
            : root.integrationInstalled ? strings.t("integration.renew").arg(root.approvalPair)
            : strings.t("integration.setup").arg(root.approvalPair)
        }
        Row {
          spacing: Style.space(8)
          Button {
            text: strings.t("integration.cancel")
            onClicked: root.dismissApproval()
          }
          Button {
            text: root.confirmRemoval ? strings.t("integration.remove")
              : root.integrationInstalled ? strings.t("integration.update") : strings.t("integration.install")
            onClicked: root.acceptApproval()
          }
        }
      }

      // Hotspot card: the QR tile beside the network it joins. While the
      // hotspot is off the tile is a quiet placeholder rather than a fake code.
      Rectangle {
        width: parent.width
        visible: !root.confirming
        height: Math.max(qrTile.height, cardInfo.implicitHeight) + Style.space(24)
        radius: Style.cornerRadius
        color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.035)
        border.color: root.hotspotActive
          ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.45)
          : root.hairline
        border.width: Math.max(1, Style.space(1))
        Behavior on border.color { enabled: root.opened; ColorAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic } }

        Rectangle {
          id: qrTile
          anchors.left: parent.left
          anchors.top: parent.top
          anchors.margins: Style.space(12)
          width: Style.space(168)
          height: width
          radius: Style.cornerRadius
          color: root.hotspotActive && root.qrReady
            ? "white"
            : Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.05)
          Behavior on color { enabled: root.opened; ColorAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic } }

          Rectangle {
            id: qrCanvas
            anchors.centerIn: parent
            property int moduleSize: root.qrReady
              ? Math.max(1, Math.floor((qrTile.width - Style.space(16)) / root.qrSize)) : 0
            width: root.qrSize * moduleSize
            height: width
            color: "white"
            visible: root.hotspotActive && root.qrReady
            opacity: visible ? 1 : 0
            scale: visible ? 1 : 0.97
            Behavior on opacity { enabled: root.opened; NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic } }
            Behavior on scale { enabled: root.opened; NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic } }

            // One Canvas paints every run instead of one Rectangle item per
            // run (a few hundred scene-graph items and bindings, always live
            // while the hotspot is up). Repaints only when the runs or the
            // module size change; the white tile behind it is the quiet zone.
            Canvas {
              id: qrPaint
              anchors.fill: parent
              property int moduleSize: qrCanvas.moduleSize
              readonly property bool drawable: root.opened && visible && available && moduleSize > 0
              property bool paintedOk: false

              // Multiple size and content signals can arrive in one layout pass.
              function invalidate() {
                paintedOk = false
                if (drawable) Qt.callLater(paintIfNeeded)
              }
              function paintIfNeeded() {
                if (drawable && !paintedOk) requestPaint()
              }
              onDrawableChanged: invalidate()
              onModuleSizeChanged: invalidate()
              Connections {
                target: root
                function onQrRunsChanged() { qrPaint.invalidate() }
              }
              onPaint: {
                if (!drawable) return
                var ctx = getContext("2d")
                if (!ctx) return
                ctx.clearRect(0, 0, width, height)
                ctx.fillStyle = "#111111"
                var runs = root.qrRuns
                var unit = moduleSize
                for (var i = 0; i < runs.length; i += 3)
                  ctx.fillRect(runs[i] * unit, runs[i + 1] * unit, runs[i + 2] * unit, unit)
                paintedOk = runs.length > 0
              }
            }
          }

          Column {
            anchors.centerIn: parent
            spacing: Style.space(6)
            visible: !(root.hotspotActive && (root.qrReady || root.qrFailed))
            Text {
              anchors.horizontalCenter: parent.horizontalCenter
              textFormat: Text.PlainText
              text: "\u{f0432}"
              color: root.foreground
              opacity: root.busy || root.hotspotActive ? 0.55 : 0.22
              font.family: Style.font.family
              font.pixelSize: Style.font.display * 1.6
              Behavior on opacity { enabled: root.opened; NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic } }
              // Breathes while the AP is coming up (or its code is still
              // drawing), like the bar mark's busy spot; still when off.
              SequentialAnimation on scale {
                running: (root.busy || (root.hotspotActive && !root.qrReady && !root.qrFailed))
                  && root.opened && Style.duration(1000) > 0
                loops: Animation.Infinite
                alwaysRunToEnd: true
                NumberAnimation { from: 1; to: 0.88; duration: Style.duration(240); easing.type: Easing.OutCubic }
                NumberAnimation { from: 0.88; to: 1; duration: Style.duration(240); easing.type: Easing.OutCubic }
              }
            }
            Text {
              anchors.horizontalCenter: parent.horizontalCenter
              textFormat: Text.PlainText
              text: root.hotspotActive ? strings.t("ui.generating.progress") : root.busy ? root.statusLabel : strings.t("ui.off")
              color: Commons.Color.muted
              font.family: Style.font.family
              font.pixelSize: root.fontCaption
            }
          }
          Button {
            anchors.centerIn: parent
            visible: root.hotspotActive && root.qrFailed
            text: strings.t("ui.retry.qr.code")
            iconText: "\u{f0450}"
            bordered: true
            foreground: root.foreground
            fontSize: root.fontBodySmall
            onClicked: root.generateQr()
          }
        }

        Column {
          id: cardInfo
          anchors.left: qrTile.right
          anchors.leftMargin: Style.space(14)
          anchors.right: parent.right
          anchors.rightMargin: Style.space(12)
          anchors.verticalCenter: qrTile.verticalCenter
          spacing: Style.space(10)

          Column {
            width: parent.width
            spacing: Style.space(2)
            PanelSectionHeader {
              fontSize: root.fontCaption
              text: strings.t("ui.network")
              foreground: root.foreground
            }
            Text {
              width: parent.width
              textFormat: Text.PlainText
              text: root.ssid !== "" ? root.ssid : "Omaspot"
              color: root.foreground
              elide: Text.ElideRight
              font.family: root.bar ? root.bar.fontFamily : Style.font.family
              font.pixelSize: root.fontSubtitle
              font.bold: true
            }
          }

          Flow {
            width: parent.width
            spacing: Style.space(6)
            Repeater {
              model: root.cardChips
              Rectangle {
                required property var modelData
                width: chipText.implicitWidth + Style.space(14)
                height: chipText.implicitHeight + Style.space(6)
                radius: height / 2
                color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.06)
                Text {
                  id: chipText
                  anchors.centerIn: parent
                  textFormat: Text.PlainText
                  text: modelData
                  color: root.foreground
                  opacity: 0.85
                  font.family: Style.font.family
                  font.pixelSize: root.fontCaption
                }
              }
            }
          }

          Text {
            width: parent.width
            textFormat: Text.PlainText
            text: root.hotspotActive && root.qrFailed ? strings.t("qr.failed")
              : root.hotspotActive ? (root.qrReady ? strings.t("qr.scan") : "")
              : root.status === "starting" ? strings.t("ui.starting.hotspot.progress")
              : root.status === "stopping" ? strings.t("ui.stopping.hotspot.progress")
              : strings.t("qr.off")
            color: Commons.Color.muted
            wrapMode: Text.Wrap
            font.family: Style.font.family
            font.pixelSize: root.fontCaption
          }
        }
      }

      // Error banner: what went wrong and what to do, with the full report one
      // click away when the backend sent one.
      Rectangle {
        visible: root.errorInfo.title !== ""
        width: parent.width
        height: errorInner.implicitHeight + Style.space(24)
        radius: Style.cornerRadius
        color: Qt.rgba(Commons.Color.urgent.r, Commons.Color.urgent.g, Commons.Color.urgent.b, 0.10)
        border.color: Qt.rgba(Commons.Color.urgent.r, Commons.Color.urgent.g, Commons.Color.urgent.b, 0.40)
        border.width: Math.max(1, Style.space(1))
        // Entrance only: confirms the failure without jumping into place.
        opacity: visible ? 1 : 0
        scale: visible ? 1 : 0.98
        Behavior on opacity { enabled: root.opened; NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic } }
        Behavior on scale { enabled: root.opened; NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic } }

        Rectangle {
          id: errorStripe
          anchors.left: parent.left
          anchors.top: parent.top
          anchors.bottom: parent.bottom
          anchors.margins: Style.space(10)
          width: Style.space(3)
          radius: width / 2
          color: Commons.Color.urgent
        }

        Column {
          id: errorInner
          anchors.left: errorStripe.right
          anchors.leftMargin: Style.space(12)
          anchors.right: errorClose.left
          anchors.rightMargin: Style.space(6)
          anchors.top: parent.top
          anchors.topMargin: Style.space(12)
          spacing: Style.space(4)

          Row {
            width: parent.width
            spacing: Style.space(8)
            Text {
              id: errorIcon
              textFormat: Text.PlainText
              text: "\u{f0028}"
              color: Commons.Color.urgent
              font.family: Style.font.family
              font.pixelSize: root.fontBody
            }
            Text {
              width: parent.width - errorIcon.width - parent.spacing
              textFormat: Text.PlainText
              text: root.errorInfo.title
              color: root.foreground
              wrapMode: Text.Wrap
              font.family: Style.font.family
              font.pixelSize: root.fontBodySmall
              font.bold: true
            }
          }
          Text {
            width: parent.width
            visible: root.errorInfo.hint !== ""
            textFormat: Text.PlainText
            text: root.errorInfo.hint
            color: Commons.Color.muted
            wrapMode: Text.Wrap
            font.family: Style.font.family
            font.pixelSize: root.fontCaption
          }
          Item {
            width: parent.width
            // Bound to the condition itself: a child of a hidden item always
            // reads as hidden, so the button cannot decide this for its parent.
            visible: root.errorReport !== "" && root.errorMessage !== ""
            height: visible ? copyLogButton.height + Style.space(6) : 0
            Button {
              id: copyLogButton
              anchors.bottom: parent.bottom
              bordered: true
              iconText: root.logCopied ? "\u{f012c}" : "\u{f018f}"
              text: root.logCopied ? strings.t("ui.copied") : strings.t("ui.copy.log")
              tooltipText: strings.t("log.copyHint")
              fontSize: root.fontCaption
              onClicked: root.copyErrorLog()
            }
          }
        }

        Button {
          fontSize: root.fontBody
          id: errorClose
          anchors.top: parent.top
          anchors.right: parent.right
          anchors.margins: Style.space(6)
          iconText: "\u{f0156}"
          tooltipText: strings.t("ui.dismiss")
          foreground: Commons.Color.muted
          onClicked: root.clearError()
        }
      }

      // Currently connected devices. Backend-parsed values only.
      // The list is capped and scrolls rather than growing the flyout, so a busy
      // hotspot cannot push the settings below it off screen. ListView contributes
      // no implicitHeight, which is what keeps the card the same size as before.
      Column {
        width: parent.width
        spacing: Style.space(6)
        visible: root.hotspotActive
        opacity: visible ? 1 : 0
        Behavior on opacity { enabled: root.opened; NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic } }

        Row {
          spacing: Style.space(8)
          PanelSectionHeader {
            fontSize: root.fontCaption
            text: strings.t("ui.connected.devices")
            foreground: root.foreground
          }
          Text {
            visible: root.namesNeedDnsmasq
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: strings.t("ui.names.need.dnsmasq")
            color: Commons.Color.muted
            font.family: Style.font.family
            font.pixelSize: root.fontCaption
          }
          Rectangle {
            id: countBadge
            visible: root.connectedCount > 0
            anchors.verticalCenter: parent.verticalCenter
            width: countText.implicitWidth + Style.space(12)
            height: countText.implicitHeight + Style.space(2)
            radius: height / 2
            color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.18)
            // A small pop when the count changes: someone joined or left.
            SequentialAnimation {
              id: badgePop
              NumberAnimation { target: countBadge; property: "scale"; to: 1.18; duration: Style.duration(90); easing.type: Easing.OutCubic }
              NumberAnimation { target: countBadge; property: "scale"; to: 1; duration: Style.duration(140); easing.type: Easing.OutCubic }
            }
            Connections {
              target: root
              function onConnectedCountChanged() {
                if (root.opened && countBadge.visible && !badgePop.running && Style.duration(1000) > 0) badgePop.start()
              }
            }
            Text {
              id: countText
              anchors.centerIn: parent
              textFormat: Text.PlainText
              text: Commons.I18n.formatNumber(root.connectedCount)
              color: Commons.Color.accent
              font.family: Style.font.family
              font.pixelSize: root.fontCaption
              font.bold: true
            }
          }
        }

        Text {
          width: parent.width
          visible: root.connectedCount === 0
          textFormat: Text.PlainText
          text: !root.scanAvailable ? strings.t("devices.scanning")
            : root.idleShutdown === "off" ? strings.t("devices.waiting")
            : root.idleMinutesLeft <= 1 ? strings.t("status.idleSoon")
            : strings.tn("status.idle", root.idleMinutesLeft).arg(Commons.I18n.formatNumber(root.idleMinutesLeft))
          wrapMode: Text.Wrap
          color: Commons.Color.muted
          font.family: Style.font.family
          font.pixelSize: root.fontCaption
        }

        ListView {
          id: deviceList
          visible: root.connectedCount > 0
          width: parent.width
          height: Math.min(contentHeight, Style.space(132))
          spacing: Style.space(2)
          clip: true
          boundsBehavior: Flickable.StopAtBounds
          interactive: contentHeight > height
          // Keep the newest row in view as entries arrive while the list scrolls.
          onCountChanged: if (count > 0 && contentHeight > height) positionViewAtBeginning()

          // A joining (or leaving) device settles in instead of popping; the
          // model is replaced wholesale, so this also softens that reset.
          add: Transition {
            NumberAnimation { property: "opacity"; from: 0; to: 1; duration: Style.duration(180); easing.type: Easing.OutCubic }
            NumberAnimation { property: "scale"; from: 0.97; to: 1; duration: Style.duration(180); easing.type: Easing.OutCubic }
          }
          displaced: Transition {
            NumberAnimation { property: "y"; duration: Style.duration(180); easing.type: Easing.OutCubic }
          }

          ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

          // Brief polls update the bar count without building hidden rows.
          model: root.opened ? root.connectedDevices : null

          delegate: Rectangle {
            required property var modelData
            width: ListView.view.width
            height: deviceRowInner.implicitHeight + Style.space(12)
            radius: Style.cornerRadius
            color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.04)

            Row {
              id: deviceRowInner
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.leftMargin: Style.space(8)
              anchors.rightMargin: Style.space(10)
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(10)

              Text {
                id: deviceIcon
                textFormat: Text.PlainText
                text: "\u{f011c}"
                color: Commons.Color.accent
                font.family: Style.font.family
                font.pixelSize: root.fontBody
                anchors.verticalCenter: parent.verticalCenter
              }
              Column {
                width: deviceRowInner.width - deviceIcon.width - deviceIp.width - deviceRowInner.spacing * 2
                anchors.verticalCenter: parent.verticalCenter
                Text {
                  width: parent.width
                  textFormat: Text.PlainText
                  text: modelData.name
                  color: root.foreground
                  elide: Text.ElideRight
                  font.family: Style.font.family
                  font.pixelSize: root.fontBodySmall
                }
                Text {
                  textFormat: Text.PlainText
                  text: strings.t("ui.connected")
                  color: Commons.Color.muted
                  font.family: Style.font.family
                  font.pixelSize: root.fontCaption
                }
              }
              Text {
                id: deviceIp
                textFormat: Text.PlainText
                text: modelData.ip !== "*" ? modelData.ip : ""
                color: Commons.Color.muted
                anchors.verticalCenter: parent.verticalCenter
                font.family: Style.font.family
                font.pixelSize: root.fontCaption
              }
            }
          }
        }
      }

      PanelSeparator {
        foreground: root.foreground
      }

      // Settings. Locked while the hotspot runs; the note says so up front
      // instead of leaving the controls to look broken.
      Item {
        width: parent.width
        height: settingsHeader.implicitHeight
        PanelSectionHeader {
          fontSize: root.fontCaption
          id: settingsHeader
          text: strings.t("ui.network.settings")
          foreground: root.foreground
        }
        Text {
          anchors.right: parent.right
          anchors.verticalCenter: settingsHeader.verticalCenter
          visible: !root.settingsEditable
          textFormat: Text.PlainText
          text: root.hotspotActive ? "\u{f033e}  " + strings.t("settings.locked") : "\u{f033e}  " + strings.t("settings.busy")
          color: Commons.Color.muted
          font.family: Style.font.family
          font.pixelSize: root.fontCaption
        }
      }

      Dropdown {
        opacity: root.settingsOpacity
        Behavior on opacity { enabled: root.opened; NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic } }
        id: upstreamDropdown
        enabled: root.opened && root.settingsEditable
        width: parent.width
        label: strings.t("ui.internet.source")
        value: root.upstream
        options: root.upstreamOptions
        foreground: root.foreground
        onChanged: root.setUpstream(value)
      }

      // Label column at a fixed width so the two segmented rows line up.
      Row {
        opacity: root.settingsOpacity
        Behavior on opacity { enabled: root.opened; NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic } }
        width: parent.width
        spacing: Style.space(10)
        Text {
          width: root.settingsLabelWidth
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: strings.t("ui.band")
          color: root.labelColor
          font.family: Style.font.family
          font.pixelSize: root.fontCaption
          font.bold: true
        }
        Rectangle {
          width: bandRow.implicitWidth + Style.space(6)
          height: bandRow.implicitHeight + Style.space(6)
          radius: Style.cornerRadius
          color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.04)
          border.color: root.hairline
          border.width: Math.max(1, Style.space(1))
          Row {
            id: bandRow
            anchors.centerIn: parent
            spacing: Style.space(2)
            Button {
              fontSize: root.fontBody
              text: "2.4 GHz"
              enabled: root.opened && root.settingsEditable
              selected: root.band === "2.4"
              onClicked: root.setBand("2.4")
            }
            Button {
              fontSize: root.fontBody
              text: "5 GHz"
              enabled: root.opened && root.settingsEditable
              selected: root.band === "5"
              onClicked: root.setBand("5")
            }
          }
        }
      }

      Row {
        opacity: root.settingsOpacity
        Behavior on opacity { enabled: root.opened; NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic } }
        width: parent.width
        spacing: Style.space(10)
        Text {
          width: root.settingsLabelWidth
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: strings.t("ui.channel")
          color: root.labelColor
          font.family: Style.font.family
          font.pixelSize: root.fontCaption
          font.bold: true
        }
        Rectangle {
          anchors.verticalCenter: parent.verticalCenter
          width: channelModeRow.implicitWidth + Style.space(6)
          height: channelModeRow.implicitHeight + Style.space(6)
          radius: Style.cornerRadius
          color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.04)
          border.color: root.hairline
          border.width: Math.max(1, Style.space(1))
          Row {
            id: channelModeRow
            anchors.centerIn: parent
            spacing: Style.space(2)
            Button {
              fontSize: root.fontBody
              text: strings.t("ui.auto")
              enabled: root.opened && root.settingsEditable
              selected: root.channelMode === "auto"
              onClicked: root.setChannelMode("auto")
            }
            Button {
              fontSize: root.fontBody
              text: strings.t("ui.manual")
              enabled: root.opened && root.settingsEditable
              selected: root.channelMode === "manual"
              onClicked: root.setChannelMode("manual")
            }
          }
        }
        TextField {
          font.pixelSize: root.fontBody
          id: channelField
          anchors.verticalCenter: parent.verticalCenter
          enabled: root.opened && root.settingsEditable
          readOnly: true
          visible: root.channelMode === "manual"
          opacity: visible ? 1 : 0
          Behavior on opacity { enabled: root.opened; NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic } }
          width: Style.space(70)
          text: root.channel
          placeholderText: root.band === "5" ? "149" : "1"
          validator: IntValidator { bottom: 1; top: 165 }
          Keys.onPressed: function(event) { root.handleFieldKey(channelField, event) }
        }
      }

      // On Auto the backend follows the band of the Wi-Fi network being
      // shared, which can differ from the band selected above.
      Text {
        visible: root.channelMode === "auto" && root.settingsEditable
        width: parent.width - root.settingsLabelWidth - Style.space(10)
        x: LayoutMirroring.enabled ? 0 : parent.width - width
        textFormat: Text.PlainText
        text: strings.t("network.autoHint")
        color: Commons.Color.muted
        wrapMode: Text.Wrap
        font.family: Style.font.family
        font.pixelSize: root.fontCaption
      }

      Row {
        opacity: root.settingsOpacity
        Behavior on opacity { enabled: root.opened; NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic } }
        width: parent.width
        spacing: Style.space(10)
        Text {
          width: root.settingsLabelWidth
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: strings.t("ui.idle.off")
          color: root.labelColor
          font.family: Style.font.family
          font.pixelSize: root.fontCaption
          font.bold: true
        }
        Rectangle {
          anchors.verticalCenter: parent.verticalCenter
          width: idleRow.implicitWidth + Style.space(6)
          height: idleRow.implicitHeight + Style.space(6)
          radius: Style.cornerRadius
          color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.04)
          border.color: root.hairline
          border.width: Math.max(1, Style.space(1))
          Row {
            id: idleRow
            anchors.centerIn: parent
            spacing: Style.space(2)
            Button {
              fontSize: root.fontBody
              text: strings.t("ui.off")
              enabled: root.opened && root.settingsEditable
              selected: root.idleShutdown === "off"
              onClicked: root.setIdleShutdown("off")
            }
            Button {
              fontSize: root.fontBody
              text: strings.t("ui.15.min")
              enabled: root.opened && root.settingsEditable
              selected: root.idleShutdown === "15"
              onClicked: root.setIdleShutdown("15")
            }
            Button {
              fontSize: root.fontBody
              text: strings.t("ui.30.min")
              enabled: root.opened && root.settingsEditable
              selected: root.idleShutdown === "30"
              onClicked: root.setIdleShutdown("30")
            }
          }
        }
      }

      Row {
        opacity: root.settingsOpacity
        Behavior on opacity { enabled: root.opened; NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic } }
        width: parent.width
        spacing: Style.space(10)
        Column {
          width: (parent.width - parent.spacing) / 2
          spacing: Style.space(4)
          Text { textFormat: Text.PlainText; text: strings.t("ui.hotspot.name"); color: root.labelColor; font.family: Style.font.family; font.pixelSize: root.fontCaption; font.bold: true }
          TextField {
            font.pixelSize: root.fontBody
            id: ssidField
            enabled: root.opened && root.settingsEditable
            readOnly: true
            width: parent.width
            text: root.ssid
            placeholderText: "Omaspot"
            Keys.onPressed: function(event) { root.handleFieldKey(ssidField, event) }
          }
        }
        Column {
          width: (parent.width - parent.spacing) / 2
          spacing: Style.space(4)
          Text { textFormat: Text.PlainText; text: strings.t("ui.security.key"); color: root.labelColor; font.family: Style.font.family; font.pixelSize: root.fontCaption; font.bold: true }
          Row {
            width: parent.width
            spacing: Style.space(4)
            TextField {
              font.pixelSize: root.fontBody
              // The kit spaces masked dots from font.pixelSize, which reads the
              // font it is writing and loops; same spacing, from the source size.
              font.letterSpacing: !root.passwordVisible && text.length > 0 ? Math.round(root.fontBody * 0.25) : 0
              id: passwordField
              enabled: root.opened && root.settingsEditable
              readOnly: true
              width: parent.width - showPassword.width - parent.spacing
              text: root.password
              password: !root.passwordVisible
              placeholderText: "8+ characters"
              Keys.onPressed: function(event) { root.handleFieldKey(passwordField, event) }
            }
            Button {
              fontSize: root.fontBody
              id: showPassword
              anchors.verticalCenter: parent.verticalCenter
              iconText: root.passwordVisible ? "\u{f0209}" : "\u{f0208}"
              tooltipText: root.passwordVisible ? strings.t("ui.hide.key") : strings.t("ui.show.key")
              foreground: Commons.Color.muted
              onClicked: root.passwordVisible = !root.passwordVisible
            }
          }
        }
      }
      Button {
        visible: root.integrationInstalled && !root.hotspotActive && !root.confirming
        enabled: root.settingsEditable
        fontSize: root.fontCaption
        text: strings.t("integration.manage")
        onClicked: root.confirmRemoval = true
      }
    }
  }
}
