import QtQuick
import qs.Commons
import qs.Commons as Commons

// Omaspot's bar mark: "the spot". A dot you broadcast from.
//
//   on       solid spot inside a ring; every few seconds a ripple runs from
//            the spot out to the ring; each connected device is a bead riding
//            the ring (up to three), creeping round a little with each ripple
//   busy     solid spot breathing, ring at half strength: starting/stopping
//   off      a small spot inside a faint ring: asleep
//   blocked  the off mark struck through: a required package is missing
//
// The bar draws this at about 12px, so the still silhouette carries the state
// (big bright spot and ring = on, small spot in a faint ring = off) and motion only adds life on top. Every state
// keeps the ring, faint or not, so the mark takes the same room in the bar
// whatever it is doing.
//
// The root is a fixed transparent Rectangle so the bar measures the mark by
// its box, not by the moving parts; otherwise the icon would rescale as the
// ripple grows. Motion is a short pulse on a timer, not a loop, so the bar is
// not redrawn every frame for as long as the hotspot runs. It stops entirely
// when animations are turned off (Style.duration returns 0).
Rectangle {
  id: mark

  property string mode: "off"
  property int clients: 0
  property color ink: Commons.Color.foreground
  // The flyout's copy of this mark sets this false while the flyout is
  // closed: an invisible ripple (or breathing spot) still costs frames.
  property bool motionEnabled: true

  readonly property bool animate: Style.duration(1000) > 0
  readonly property real unit: width / 24
  readonly property bool isOn: mode === "on"
  readonly property bool lit: mode === "on" || mode === "busy"
  readonly property int beads: isOn ? Math.min(clients, 3) : 0
  readonly property real ringSize: width * 0.9
  readonly property real stroke: Math.max(1, unit * 2.4)
  readonly property real spotSize: width * 0.42
  readonly property real beadSize: Math.max(3, unit * 6)
  // On the ring, but never past the mark's box, or the bar would rescale it.
  readonly property real beadReach: Math.min((ringSize - stroke) / 2, (width - beadSize) / 2)

  // 0..1 progress of the ripple (1 = finished, invisible), and the beads'
  // angle in degrees.
  property real phase: 1
  property real orbit: 0
  readonly property bool pulsing: isOn && animate && visible && motionEnabled

  color: "transparent"

  function pulse() {
    if (!pulsing) return
    ripple.restart()
    if (beads > 0) {
      orbit = orbit % 360
      creep.from = orbit
      creep.to = orbit + 40
      creep.restart()
    }
  }

  onPulsingChanged: if (pulsing) pulse()

  Timer {
    interval: 6000
    repeat: true
    running: mark.pulsing
    onTriggered: mark.pulse()
  }

  NumberAnimation {
    id: ripple
    target: mark
    property: "phase"
    from: 0
    to: 1
    duration: 2200
    easing.type: Easing.OutSine
  }
  NumberAnimation {
    id: creep
    target: mark
    property: "orbit"
    duration: 2200
    easing.type: Easing.InOutSine
  }

  // The ring: the broadcast range. Faint while asleep, half strength while
  // busy, full when on.
  Rectangle {
    anchors.centerIn: parent
    width: mark.ringSize
    height: width
    radius: width / 2
    color: "transparent"
    border.width: mark.stroke
    border.color: mark.ink
    opacity: mark.isOn ? 1 : mark.lit ? 0.45 : 0.3
  }

  // The ripple: leaves the spot and fades as it reaches the ring.
  Rectangle {
    visible: mark.isOn && mark.phase < 1
    anchors.centerIn: parent
    width: mark.spotSize + (mark.ringSize - mark.spotSize) * mark.phase
    height: width
    radius: width / 2
    color: "transparent"
    border.width: Math.max(1, mark.unit * 1.8)
    border.color: mark.ink
    opacity: 0.75 * (1 - mark.phase)
  }

  // The spot: full size when lit, a small ember when asleep. (A hollow spot
  // blurs into a blob at bar size, so size carries the difference.)
  Rectangle {
    anchors.centerIn: parent
    width: mark.lit ? mark.spotSize : mark.width * 0.24
    height: width
    radius: width / 2
    color: mark.ink

    SequentialAnimation on scale {
      running: mark.mode === "busy" && mark.animate && mark.visible && mark.motionEnabled
      loops: Animation.Infinite
      alwaysRunToEnd: true
      NumberAnimation { from: 1; to: 0.62; duration: 560; easing.type: Easing.InOutSine }
      NumberAnimation { from: 0.62; to: 1; duration: 560; easing.type: Easing.InOutSine }
    }
  }

  // Not installed: a slash across the whole mark, ring to ring.
  Rectangle {
    visible: mark.mode === "blocked"
    anchors.centerIn: parent
    width: mark.stroke
    height: mark.ringSize
    radius: width / 2
    rotation: 45
    color: mark.ink
  }

  // One bead per connected device, sitting on the ring and evenly spaced.
  // Solid and larger than the ring's stroke, so at bar size it reads as a dot
  // on the ring rather than a break in it.
  Repeater {
    model: mark.beads
    Rectangle {
      required property int index
      readonly property real angle: (mark.orbit + index * 360 / Math.max(1, mark.beads) - 45) * Math.PI / 180
      readonly property real reach: mark.beadReach
      width: mark.beadSize
      height: width
      radius: width / 2
      color: mark.ink
      x: mark.width / 2 + Math.cos(angle) * reach - width / 2
      y: mark.height / 2 + Math.sin(angle) * reach - height / 2
    }
  }
}
