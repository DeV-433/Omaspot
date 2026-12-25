// Regression checks for Model.js, the pure parsing/validation layer.
// Run with: node --test tests/model.test.js   (no dependencies)
"use strict"

const test = require("node:test")
const assert = require("node:assert/strict")
const Model = require("../Model.js")
const en = require("../i18n/en.json")
const strings = {
  t: key => en[key],
  idleBody: minutes => en["notice.idleBody"][minutes === 1 ? "one" : "other"].replace("%1", minutes),
  channelLabel: channel => en["notice.channel"].replace("%1", channel),
  startedBody: network => en["notice.startedBody"].replace("%1", () => network),
}

test("defaults are the fresh-install state", () => {
  assert.deepEqual(Model.defaults(), {
    ssid: "Omaspot",
    password: "",
    band: "2.4",
    channelMode: "auto",
    channel: "1",
    upstream: "auto",
    idleShutdown: "off"
  })
})

test("parseState tolerates malformed input and normalizes bad values", () => {
  assert.equal(Model.parseState("not json").ssid, "Omaspot")
  assert.equal(Model.parseState("").band, "2.4")
  const state = Model.parseState(JSON.stringify({ band: "6", channelMode: "weird", ssid: "" }))
  assert.equal(state.band, "2.4")
  assert.equal(state.channelMode, "auto")
  assert.equal(state.ssid, "Omaspot")
  // Idle presets survive (numbers included); anything else falls back to off.
  assert.equal(Model.parseState(JSON.stringify({ idleShutdown: "30" })).idleShutdown, "30")
  assert.equal(Model.parseState(JSON.stringify({ idleShutdown: 15 })).idleShutdown, "15")
  assert.equal(Model.parseState(JSON.stringify({ idleShutdown: "45" })).idleShutdown, "off")
  assert.equal(Model.parseState("{}").idleShutdown, "off")
})

test("parseStatus reads the tab-separated status line", () => {
  const active = Model.parseStatus("active\tap0\t1234\t\t\t149\t5745")
  assert.equal(active.state, "active")
  assert.equal(active.hotspotInterface, "ap0")
  assert.equal(active.liveChannel, "149")
  assert.equal(active.liveBand, "5")
  assert.equal(active.shutdown, false)

  const low = Model.parseStatus("inactive\t\t\t\tomaspot: The hotspot stopped unexpectedly||hint")
  assert.equal(low.state, "inactive")
  assert.equal(low.reason, "The hotspot stopped unexpectedly||hint")
  assert.equal(low.liveBand, "")

  const down = Model.parseStatus("inactive\t\t\t\t\tshutdown")
  assert.equal(down.shutdown, true)
})

test("parseError prefers the last structured line and splits title/hint", () => {
  assert.deepEqual(Model.parseError(""), { title: "", hint: "" })
  assert.deepEqual(Model.parseError("omaspot: Title here||Do this next"), { title: "Title here", hint: "Do this next" })
  assert.deepEqual(Model.parseError("noise\nomaspot: Real||Fix\ntrailing"), { title: "Real", hint: "Fix" })
  assert.deepEqual(Model.parseError("just a title"), { title: "just a title", hint: "" })
})

test("parseInterfaces dedupes and labels by type", () => {
  const ifaces = Model.parseInterfaces("wlan0\twifi\neth0\tethernet\nwlan0\twifi\n")
  assert.deepEqual(ifaces.map(i => i.value), ["wlan0", "eth0"])
  assert.equal(ifaces[0].label, "wlan0 · wifi")
  assert.deepEqual(Model.parseInterfaces(""), [])
})

test("parseClients validates fields and dedupes by mac", () => {
  const raw = [
    "aa:a5:3d:81:67:be\t192.168.12.67\trealme-GT-6T\tconnected",
    "aa:a5:3d:81:67:be\t192.168.12.67\trealme-GT-6T\tconnected",
    "not-a-mac\t192.168.12.68\tphone\tconnected",
    "bb:bb:bb:bb:bb:bb\t*\tbad name with spaces\tconnected",
    "cc:cc:cc:cc:cc:cc\tnot-an-ip\t\tseen"
  ].join("\n")
  const clients = Model.parseClients(raw)
  assert.equal(clients.length, 3)
  assert.deepEqual(clients[0], { mac: "aa:a5:3d:81:67:be", ip: "192.168.12.67", name: "realme-GT-6T" })
  // Unusable hostname falls back to the MAC tail; a bad IP becomes "*".
  assert.equal(clients[1].name, "Device BB:BB")
  assert.equal(clients[1].ip, "*")
  assert.equal(clients[2].ip, "*")
})

test("dnsmasqMissing only fires on an explicit missing dnsmasq line", () => {
  assert.equal(Model.dnsmasqMissing("ok\tdnsmasq\tdnsmasq\tblocking\n"), false)
  assert.equal(Model.dnsmasqMissing("missing\tdnsmasq\tdnsmasq\tblocking\n"), true)
  assert.equal(Model.dnsmasqMissing("missing\tnmcli\tnetworkmanager\tblocking\n"), false)
  assert.equal(Model.dnsmasqMissing(""), false)
})

test("parseAsciiQr turns qrencode output into runs", () => {
  // Smallest geometry the parser accepts: 21 modules, 42 chars per line.
  const blank = " ".repeat(42)
  const lines = Array.from({ length: 21 }, () => blank)
  lines[0] = "##" + blank.slice(2)
  lines[2] = "####" + blank.slice(4)
  const qr = Model.parseAsciiQr(lines.join("\n"))
  assert.equal(qr.size, 21)
  assert.deepEqual(qr.runs, [0, 0, 1, 0, 2, 2])
  lines[20] = blank.slice(4) + "####"
  assert.deepEqual(Model.parseAsciiQr(lines.join("\r\n") + "\r\n").runs.slice(-3), [19, 20, 2])
})

test("blank, truncated and malformed QR output cannot start a repaint loop", () => {
  const blank = " ".repeat(42)
  const rows = Array(21).fill(blank)
  const invalid = { runs: [], size: 0 }
  assert.deepEqual(Model.parseAsciiQr(rows.join("\n")), invalid)
  for (const first of ["##", "# " + blank.slice(2), "XX" + blank.slice(2), blank + "##"]) {
    rows[0] = first
    assert.deepEqual(Model.parseAsciiQr(rows.join("\n")), invalid)
  }
  assert.deepEqual(Model.parseAsciiQr("too short"), invalid)
})

test("validChannelForBand knows both bands and rejects crossovers", () => {
  assert.equal(Model.validChannelForBand("2.4", "6"), true)
  assert.equal(Model.validChannelForBand("2.4", "149"), false)
  assert.equal(Model.validChannelForBand("5", "149"), true)
  assert.equal(Model.validChannelForBand("5", "1"), false)
  assert.equal(Model.validChannelForBand("6", "1"), false)
})

test("validate enforces SSID bytes, passphrase shape, and manual channels", () => {
  const ok = { ssid: "Home", password: "correct horse", band: "2.4", channelMode: "manual", channel: "6" }
  assert.deepEqual(Model.validate(strings, ok), [])
  assert.equal(Model.validate(strings, { ...ok, ssid: "" }).length, 1)
  assert.equal(Model.validate(strings, { ...ok, ssid: "é".repeat(17) }).length, 1) // 34 UTF-8 bytes
  assert.equal(Model.validate(strings, { ...ok, password: "short" }).length, 1)
  assert.equal(Model.validate(strings, { ...ok, password: "pässword123" }).length, 1)
  assert.equal(Model.validate(strings, { ...ok, channel: "149" }).length, 1)
  assert.equal(Model.utf8Length("é"), 2)
})

test("replaceTextRange applies bounded edits and rejects bad ones", () => {
  assert.deepEqual(Model.replaceTextRange("abc", 1, 2, "XY", 10, false), { text: "aXYc", cursor: 3 })
  assert.equal(Model.replaceTextRange("abc", 0, 0, "a".repeat(20), 10, false), null)
  assert.equal(Model.replaceTextRange("149", 3, 3, "a", 3, true), null)
  assert.equal(Model.replaceTextRange("149", 3, 3, "2", 3, true), null) // would exceed 3 chars
  assert.deepEqual(Model.replaceTextRange("14", 2, 2, "9", 3, true), { text: "149", cursor: 3 })
  assert.equal(Model.replaceTextRange("abc", 0, 0, "\n", 10, false), null)
})

test("idle shutdown describes the actual idle window", () => {
  for (const minutes of [15, 30]) {
    const notice = Model.idleStopNotice(strings, minutes)
    assert.match(notice.summary, /turned off automatically/)
    assert.equal(notice.body, "No devices were connected for " + minutes + " minutes.")
  }
})

test("start notices only include live radio details", () => {
  const notice = Model.startedNotice(strings, "Home", "5", "36")
  assert.equal(notice.summary, "Hotspot is on")
  assert.match(notice.body, /QR code/)
  assert.match(notice.body, /Home · 5 GHz · channel 36/)
  assert.doesNotMatch(Model.startedNotice(strings, "Home", "", "").body, /GHz|channel/)
})

test("structured errors keep the diagnosis and specific remedy, even with a report", () => {
  for (const [summary, body] of [
    ["Permission was denied", "Check your NetworkManager permissions."],
    ["Internet source differs from the default route", "Set Internet source to Auto to share eth0."],
    ["dnsmasq is missing", "Install it with yay -S --needed dnsmasq"],
    ["New backend failure", "Try this specific fix."]
  ]) {
    const info = Model.parseError("omaspot: " + summary + "||" + body)
    assert.deepEqual(Model.errorNotice(strings, info.title, info.hint, true), { summary, body })
  }
  assert.match(Model.errorNotice(strings, "Profile creation failed", "", true).body, /Copy log/)
  assert.doesNotMatch(Model.errorNotice(strings, "Profile creation failed", "", false).body, /Copy log/)
  assert.match(Model.errorNotice(strings, "Security key must be 8–63 characters", "", false).body, /8–63/)
})

test("only a confirmed empty scan can trigger idle shutdown", () => {
  const device = "aa:bb:cc:dd:ee:ff\t*\tPhone\tconnected\n"
  assert.deepEqual(Model.parseSnapshot("stations=0\n"), [])
  for (const raw of ["", "stations=0", "stations=1\n", "stations=0\n" + device,
                     "stations=1\nbad row\n", "stations=2\n" + device + device])
    assert.equal(Model.parseSnapshot(raw), null)
  assert.deepEqual(Model.parseSnapshot("stations=1\n" + device), Model.parseClients(device))
})

test("shared tooltip and notification text cannot contain markup", () => {
  const ssid = '<img src="example">'
  for (const value of [ssid, Model.startedNotice(strings, ssid, "5", "36").body,
                       Model.errorNotice(strings, ssid, ssid, false).summary, Model.errorNotice(strings, ssid, ssid, false).body])
    assert.doesNotMatch(Model.displayText(value), /[<>]/)
  assert.equal(Model.displayText("Café & Co."), "Café & Co.")
})

test("failed status checks never report the hotspot as off", () => {
  for (const raw of ["", "unknown\n", "unexpected output"])
    assert.equal(Model.parseStatus(raw).state, "unknown")
  assert.equal(Model.parseStatus("inactive\n").state, "inactive")
})

test("settings never supply a shared fallback password", () => {
  for (const raw of ["", "not json", "{}", '{"password":null}'])
    assert.equal(Model.parseState(raw).password, "")
  assert.equal(Model.parseState('{"password":"keep this key"}').password, "keep this key")
})

test("SSID validation rejects line separators and malformed UTF-16 without throwing", () => {
  const state = { ...Model.defaults(), password: "test-key" }
  for (const ssid of ["a\nb", "a\rb", "a\x00b", "a\x85b", "a\u2028b", "a\u2029b", "\ud800"])
    assert.deepEqual(Model.validate(strings, { ...state, ssid }), [en["validation.name"]])
  assert.deepEqual(Model.validate(strings, { ...state, ssid: "📡".repeat(8) }), [])
})

test("combined polls preserve scan completeness and inactive diagnostics", () => {
  const active = "active\twlan0\t0\t\t\t6\t2437\n"
  const scan = raw => Model.parseSnapshot(Model.parseStatus(active + raw).snapshot)
  assert.deepEqual(scan("stations=0\n"), [])
  assert.equal(scan("stations=0"), null)
  assert.equal(scan(""), null)
  assert.equal(scan("stations=1\n"), null)
  assert.equal(scan("stations=1\naa:bb:cc:dd:ee:ff\t*\t*\tconnected\n").length, 1)
  assert.equal(Model.parseStatus("inactive\t\t\t\tfailed\nreport\n").report, "report")
})

test("malformed saved credentials never become a predictable passphrase", () => {
  for (const password of [{}, ["password"], 12345678, true]) {
    const state = Model.parseState(JSON.stringify({ password, ssid: {}, upstream: "-bad" }))
    assert.equal(state.password, "")
    assert.equal(state.ssid, "Omaspot")
    assert.equal(state.upstream, "-bad") // Never silently switch a selected source to Auto.
  }
  assert.equal(Model.parseState('{"password":"12345678"}').password, "12345678")
})

test("pending and truncated status cannot confirm activation", () => {
  assert.equal(Model.parseStatus("pending\n").pending, true)
  for (const raw of ["pending\n", "active", "active\t\t0", "active\twlan0", "active\t-bad\t0\t\t\t"])
    assert.equal(Model.parseStatus(raw).state, "unknown")
})

test("incomplete or inconsistent stations never count as a successful scan", () => {
  const row = "aa:bb:cc:dd:ee:ff\t10.42.0.8\tphone\tconnected\n"
  for (const data of [row.trimEnd(), row + row, row + "noise\n", row.replace("connected", "seen")])
    assert.equal(Model.parseSnapshot("stations=1\n" + data), null)
  assert.equal(Model.parseSnapshot("stations=0\n\n"), null)
  assert.equal(Model.parseClients(row.replace("10.42", "301.42"))[0].ip, "*")
  assert.equal(Model.parseClients(row.replace("10.42.0.8", "255.255.255.255"))[0].ip, "255.255.255.255")
  assert.equal(Model.parseClients(row.replace("10.42.0.8", "0.0.0.0"))[0].ip, "0.0.0.0")
  assert.equal(Model.parseClients(row.replace("10.42.0.8", "256.0.0.1"))[0].ip, "*")
  assert.equal(Model.parseClients(row.replace("10.42.0.8", "10.42.0.999"))[0].ip, "*")
  assert.equal(Model.parseClients(row.replace("10.42.0.8", "10.42.0"))[0].ip, "*")
})
