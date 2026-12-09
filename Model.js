// Pure parsing and validation helpers for Omaspot. Keeping these outside the
// QML entry point makes the backend protocol easy to test without Quickshell.

function defaults() {
  return {
    ssid: "Omaspot",
    password: "omaspot123",
    band: "2.4",
    channelMode: "auto",
    channel: "1",
    upstream: "auto",
    idleShutdown: "off"
  }
}

function parseState(raw) {
  var result = defaults()
  if (!raw || String(raw).trim() === "") return result

  try {
    var value = JSON.parse(String(raw)) || {}
    var keys = ["ssid", "password", "band", "channelMode", "channel", "upstream", "idleShutdown"]
    for (var i = 0; i < keys.length; i++) {
      var key = keys[i]
      if (value[key] !== undefined && value[key] !== null)
        result[key] = String(value[key])
    }
  } catch (e) {
    // A malformed state should never stop the shell. Defaults remain usable.
  }

  if (result.band !== "2.4" && result.band !== "5") result.band = "2.4"
  if (result.channelMode !== "auto" && result.channelMode !== "manual") result.channelMode = "auto"
  // Idle auto-shutdown presets, in minutes with no device connected; "off" is
  // the default and the fallback for anything unrecognized.
  if (result.idleShutdown !== "15" && result.idleShutdown !== "30") result.idleShutdown = "off"
  if (result.ssid === "") result.ssid = "Omaspot"
  return result
}

function parseStatus(raw) {
  var lines = String(raw || "").trim().split(/\r?\n/)
  var line = lines[0] || "inactive"
  var fields = line.split("\t")
  return {
    state: fields[0] === "active" ? "active" : "inactive",
    hotspotInterface: fields[1] || "",
    // The running AP's real channel and frequency, which can differ from the
    // saved band when it follows the Wi-Fi network it shares.
    liveChannel: /^[0-9]+$/.test(fields[5] || "") ? fields[5] : "",
    liveBand: /^[0-9]+$/.test(fields[6] || "") ? (Number(fields[6]) < 3000 ? "2.4" : "5") : "",
    // Why the hotspot went away; only present on the poll that noticed it.
    reason: String(fields[4] || "").replace(/^omaspot:\s*/i, "").trim(),
    // The hotspot ended because the system is shutting down: say nothing.
    shutdown: fields[0] !== "active" && fields[5] === "shutdown",
    // On that same poll, the diagnostic report follows the status line.
    report: lines.slice(1).join("\n").trim()
  }
}

// Backend errors arrive as "title||hint" (see fmt_error in omaspotctl): a short
// headline and an optional next step. Anything without "||" is a bare title.
function parseError(raw) {
  var text = String(raw || "").trim()
  if (text === "") return { title: "", hint: "" }
  // stderr can carry stray lines (shell warnings) around the real message;
  // prefer the last line in the structured format when there is one.
  var lines = text.split(/\r?\n/)
  for (var i = lines.length - 1; i >= 0; i--) {
    if (lines[i].indexOf("||") >= 0) { text = lines[i]; break }
  }
  text = text.trim().replace(/^omaspot:\s*/i, "")
  if (text.indexOf("||") < 0) return { title: text, hint: "" }
  var parts = text.split("||")
  return {
    title: String(parts[0] || "").trim(),
    hint: String(parts[1] || "").trim()
  }
}

// Desktop notifications speak in Omaspot's own voice. Each known error gets a
// playful headline that still says what went wrong, and a playful body that
// keeps the useful part (the fix, the command, the interface name). Bodies
// stay within about two lines, which is all a notification card shows. The
// flyout's banner keeps the plain wording.
//
// Each entry: [pattern on the plain title, headline, body]. A body may be a
// function of (hint, title) for errors whose hint carries specifics.
var FUN_NOTICES = [
  [/network address/i, "Someone stole Omaspot's parking spot",
    "Probably an old hotspot that never went home. Copy log in Omaspot names the culprit."],
  [/interface is blocking|card is still held/i, "Your Wi-Fi card is haunted",
    function(hint) {
      var m = /sudo iw dev (\S+) del/.exec(hint)
      return "A leftover hotspot is still possessing it. Exorcise it with: sudo iw dev "
        + (m ? m[1] : "apN") + " del"
    }],
  [/still running in the background/i, "There's a ghost in the machine",
    function(hint) {
      var m = /sudo kill ([0-9 ]+)/.exec(hint)
      return "An old hotspot is still haunting the background. Banish it with: sudo kill "
        + (m ? m[1].trim() : "<pid>")
    }],
  [/could not be shut down/i, "The old hotspot won't leave the party",
    "It stopped working but is still hogging the dance floor. Try again in a few seconds."],
  [/can't host a hotspot/i, "This Wi-Fi card has stage fright",
    "Its driver never learned access point mode. Some cards just aren't party people."],
  [/busy on another channel/i, "Your Wi-Fi is on the wrong station",
    "It only hosts on the channel it's already chatting on. Set the channel to Auto."],
  [/channel isn't allowed/i, "That channel is a no-fly zone",
    "Local radio rules say no. Set the channel to Auto, or try 2.4 GHz."],
  [/radio refused/i, "The Wi-Fi radio gave a hard no",
    "Wi-Fi might be off, or rfkill is sitting on it. Turn Wi-Fi on, or try 2.4 GHz."],
  [/can't share the Wi-Fi it runs on/i, "Omaspot can't share the branch it's on",
    "It can't pass along the Wi-Fi it's beaming on. Pick another internet source, like Ethernet."],
  [/internet source isn't available|no active upstream/i, "Nothing to share but good vibes",
    "There's no internet connection to pass around. Get online first, then try again."],
  [/adapter not found|no wi-fi interface/i, "Your Wi-Fi adapter has left the building",
    "It's not answering roll call. Is Wi-Fi switched on, and is the adapter plugged in?"],
  [/operation is still running/i, "Easy there, one thing at a time",
    "Another hotspot job is still mid-juggle. Wait a few seconds and try again."],
  [/start is already in progress/i, "Hold your horses, Omaspot is waking up",
    "It's already stretching and yawning. Give it a moment."],
  [/already running/i, "Omaspot is already the life of the party",
    "A hotspot is already running. One is plenty; two would just argue."],
  [/went to sleep/i, "Omaspot took a nap with your laptop",
    "Hotspots don't survive suspend. Flip it back on and your devices will find their way home."],
  [/lost its wi-fi link/i, "Omaspot lost the plot (and the signal)",
    "The Wi-Fi radio went quiet and stayed quiet. Flip the hotspot back on."],
  [/stopped unexpectedly/i, "Omaspot fainted out of nowhere",
    "No warning, no goodbye. Flip it back on and see if it sticks."],
  [/exited before becoming active/i, "Omaspot tripped over its own antenna",
    "It made it to the front door, then went back to bed. Try again?"],
  [/couldn't start|could not start the hotspot/i, "Omaspot refuses to get out of bed",
    "It hit snooze on the hotspot. Open Omaspot for the details."],
  [/permission was denied|authorization was cancelled/i, "No password, no party",
    "The password prompt got the cold shoulder, so the hotspot stayed home."],
  [/did not stop|could not stop|could not request hotspot shutdown/i, "Omaspot won't go to bed",
    "It's having way too much fun. Give it a moment, then try again."],
  [/^hotspot stopped$/i, "Omaspot clocked out early",
    "The hotspot stopped. Flip it back on whenever the crowd wants Wi-Fi again."],
  [/QR code/i, "The QR code came out as modern art",
    "Couldn't draw the join code. Turn the hotspot off and on to redraw it."],
  [/restrict access to omaspot settings/i, "Omaspot couldn't lock its diary",
    "The settings file (security key included) couldn't be made private to you."],
  [/refusing to (touch|stop)/i, "Omaspot smells something fishy in /tmp",
    "A stranger owns its folder there. Clear it with: sudo rm -rf /tmp/create_ap.common.conf"]
]

function funNotice(title, hint, hasLog) {
  var plainTitle = String(title || "").trim()
  var plainHint = String(hint || "").trim()
  var summary = ""
  var body = ""
  var missing = /^(\S+) is missing$/.exec(plainTitle) || /^Omaspot still needs (.+)$/.exec(plainTitle)
  if (missing) {
    summary = "Omaspot forgot to pack " + missing[1]
    body = "Can't leave the house without it. Pack it with: yay -S --needed " + missing[1]
  }
  for (var i = 0; summary === "" && i < FUN_NOTICES.length; i++) {
    var entry = FUN_NOTICES[i]
    if (!entry[0].test(plainTitle)) continue
    summary = entry[1]
    body = typeof entry[2] === "function" ? entry[2](plainHint, plainTitle) : entry[2]
  }
  if (summary === "") {
    // Unknown error: a fun opener, then the plain facts.
    summary = "Omaspot stubbed its toe"
    body = plainHint !== "" ? plainTitle + "\n" + plainHint : plainTitle
  }
  // A report was kept: point at it when that still fits on the card's two
  // lines. The flyout shows the Copy log button either way.
  var logNote = " (Copy log has the juicy details.)"
  if (hasLog && !/copy log/i.test(body) && body.length + logNote.length <= 92) body += logNote
  return { summary: summary, body: body }
}

// The idle auto-shutdown notice: the hotspot stopped itself, say so kindly.
function funIdleStop(minutes) {
  return {
    summary: "Omaspot turned itself off",
    body: "No devices joined for " + minutes + " minutes, so the hotspot called it a night."
  }
}

// The "it worked" notice for a quick start from the bar.
function funStarted(ssid, bandLabel, channel) {
  return {
    summary: "Omaspot is live and beaming",
    body: (ssid || "Omaspot") + " is up on " + bandLabel
      + (channel ? ", channel " + channel : "") + ". Bring your friends, the Wi-Fi's on you."
  }
}

function parseInterfaces(raw) {
  var lines = String(raw || "").split(/\r?\n/)
  var result = []
  var seen = {}
  for (var i = 0; i < lines.length; i++) {
    var fields = lines[i].split("\t")
    var name = String(fields[0] || "").trim()
    var type = String(fields[1] || "").trim()
    if (name === "" || seen[name]) continue
    seen[name] = true
    result.push({ value: name, label: name + (type ? " · " + type : "") })
  }
  return result
}

function parseAsciiQr(raw) {
  // qrencode's ASCII renderer uses two characters per QR module and retains
  // the quiet zone. Do not trim lines: leading/trailing spaces are data.
  var lines = String(raw || "").replace(/\r/g, "").split("\n")
  while (lines.length > 0 && lines[lines.length - 1] === "") lines.pop()
  if (lines.length === 0) return { rows: [], runs: [], size: 0 }

  var maxWidth = 0
  for (var i = 0; i < lines.length; i++) maxWidth = Math.max(maxWidth, lines[i].length)
  if (maxWidth < 21 || maxWidth % 2 !== 0 || lines.length !== maxWidth / 2)
    return { rows: [], runs: [], size: 0 }

  var rows = []
  for (var r = 0; r < lines.length; r++) {
    var line = lines[r]
    while (line.length < maxWidth) line += " "
    var row = ""
    for (var c = 0; c < maxWidth; c += 2)
      row += (line.charAt(c) === "#" || line.charAt(c + 1) === "#") ? "1" : "0"
    rows.push(row)
  }
  return { rows: rows, runs: qrRuns(rows), size: rows.length }
}

// Each row's horizontal runs of dark modules as { x, y, w } in modules, so the
// panel draws one rectangle per run instead of one per module (a 37-module
// code is 1369 modules but only a few hundred runs). Runs never cross a module
// edge, so the drawn code is identical.
function qrRuns(rows) {
  var runs = []
  for (var y = 0; y < rows.length; y++) {
    var row = rows[y]
    var x = 0
    while (x < row.length) {
      if (row.charAt(x) !== "1") { x++; continue }
      var start = x
      while (x < row.length && row.charAt(x) === "1") x++
      runs.push({ x: start, y: y, w: x - start })
    }
  }
  return runs
}

function parseClients(raw) {
  // Backend protocol: one device per line, tab separated, as
  // mac, ip, hostname, state. Every field is re-validated here so a malformed
  // or spoofed backend response still cannot put unexpected text in the flyout.
  var lines = String(raw || "").replace(/\r/g, "").split("\n")
  var result = []
  var seen = {}
  for (var i = 0; i < lines.length; i++) {
    if (lines[i].trim() === "") continue
    var fields = lines[i].split("\t")
    if (fields.length < 4) continue

    var mac = String(fields[0] || "").trim()
    var ip = String(fields[1] || "").trim()
    var name = String(fields[2] || "").trim()
    var state = String(fields[3] || "").trim()

    if (!/^([0-9a-f]{2}:){5}[0-9a-f]{2}$/.test(mac)) continue
    if (seen[mac]) continue
    seen[mac] = true

    if (ip !== "*" && !/^([0-9]{1,3}\.){3}[0-9]{1,3}$/.test(ip)) ip = "*"
    // No usable name (common with phones that hide their real address): label
    // it by the end of its MAC rather than showing the whole address.
    if (!/^[A-Za-z0-9._-]{1,64}$/.test(name)) name = "Device " + mac.slice(-5).toUpperCase()

    result.push({ mac: mac, ip: ip, name: name, connected: state === "connected" })
  }
  return result
}

// Dependency report from `omaspotctl doctor`.
//
// Per dependency line: state <TAB> command <TAB> package <TAB> level.
// The current doctor reports the blocking create_ap dependency and emits a
// validated install command only when it is missing.
function parseDoctor(raw) {
  var lines = String(raw || "").replace(/\r/g, "").split("\n")
  var blocking = []
  var install = ""
  for (var i = 0; i < lines.length; i++) {
    if (lines[i].trim() === "") continue
    var fields = lines[i].split("\t")
    if (fields[0] === "install") {
      // Only ever offer to copy a plain pacman invocation. The backend is
      // trusted, but this string lands on the clipboard, so it is constrained
      // here rather than passed through unchecked.
      var candidate = String(fields[1] || "").trim()
      if (/^yay -S --needed( [A-Za-z0-9._+-]+)+$/.test(candidate)) install = candidate
      continue
    }
    if (fields.length < 4 || fields[0] !== "missing" || fields[3] !== "blocking") continue
    var pkg = String(fields[2] || "").trim()
    if (!/^[A-Za-z0-9._+-]+$/.test(pkg)) continue
    var entry = { command: String(fields[1] || "").trim(), package: pkg }
    blocking.push(entry)
  }
  return { blocking: blocking, install: install }
}

function validChannelForBand(band, value) {
  var channel = String(value)
  if (band === "2.4") return /^(1|2|3|4|5|6|7|8|9|10|11|12|13)$/.test(channel)
  if (band === "5") return /^(36|40|44|48|52|56|60|64|100|104|108|112|116|120|124|128|132|136|140|144|149|153|157|161|165)$/.test(channel)
  return false
}

// Wi-Fi limits the network name to 32 bytes, not characters, so an accent or
// an emoji costs more than one.
function utf8Length(text) {
  return unescape(encodeURIComponent(String(text || ""))).length
}

function validate(state) {
  var errors = []
  if (!state.ssid || state.ssid.length < 1 || utf8Length(state.ssid) > 32)
    errors.push("Hotspot name must be 1–32 characters (emoji and accents count double or more)")
  if (!state.password || state.password.length < 8 || state.password.length > 63)
    errors.push("Security key must be 8–63 characters")
  // A WPA passphrase is printable ASCII only; hostapd rejects anything else.
  else if (!/^[\x20-\x7e]+$/.test(state.password))
    errors.push("Security key can only use plain letters, digits and symbols (no emoji or accents)")
  if (state.channelMode === "manual" && !validChannelForBand(state.band, state.channel))
    errors.push("Choose a valid Wi-Fi channel for the selected band")
  return errors
}

// Apply a bounded insertion or deletion to a text input. Returning null means
// the proposed edit is invalid, so callers can leave the field unchanged.
function replaceTextRange(value, start, end, insertion, maxLength, digitsOnly) {
  var current = String(value || "")
  var added = String(insertion || "")
  var first = Math.max(0, Math.min(current.length, Math.min(start, end)))
  var last = Math.max(first, Math.min(current.length, Math.max(start, end)))
  if (/[\u0000-\u001f\u007f]/.test(added)) return null

  var next = current.slice(0, first) + added + current.slice(last)
  if (next.length > maxLength || (digitsOnly && !/^\d*$/.test(next))) return null
  return { text: next, cursor: first + added.length }
}

if (typeof module !== "undefined") {
  module.exports = {
    defaults: defaults,
    parseState: parseState,
    parseStatus: parseStatus,
    parseError: parseError,
    funNotice: funNotice,
    funStarted: funStarted,
    funIdleStop: funIdleStop,
    parseInterfaces: parseInterfaces,
    parseClients: parseClients,
    parseDoctor: parseDoctor,
    parseAsciiQr: parseAsciiQr,
    qrRuns: qrRuns,
    validChannelForBand: validChannelForBand,
    validate: validate,
    utf8Length: utf8Length,
    replaceTextRange: replaceTextRange
  }
}
