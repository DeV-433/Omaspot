import QtQuick
import QtQuick.Shapes
import qs.Commons
import qs.Commons as Commons

// A tiny saucer. Its pilot sleeps at a tilt, levels out for takeoff and
// beams a signal down to three landing lights, one per connected device.
Rectangle {
  id: mark

  property string mode: "off"
  property int clients: 0
  property color ink: Commons.Color.foreground
  property color signalColor: ink
  property bool detailed: false
  property bool motionEnabled: true

  readonly property bool flying: mode === "on"
  readonly property bool launching: mode === "busy"
  readonly property bool awake: flying || launching
  readonly property bool moving: visible && motionEnabled && Style.duration(180) > 0
  readonly property int lights: flying ? Math.min(3, clients) : 0

  // Keep the optical bounds fixed as the saucer moves. Omarchy measures
  // all descendants of a custom icon to scale it into the status slot.
  color: "transparent"
  clip: true

  Item {
    width: 24
    height: 24
    anchors.centerIn: parent
    scale: mark.width / 24

    Item {
      width: 24
      height: 16
      y: mark.awake ? 0 : 4
      rotation: mark.awake ? 0 : -14
      Behavior on y { enabled: mark.moving; NumberAnimation { duration: Style.duration(240); easing.type: Easing.OutCubic } }
      Behavior on rotation { enabled: mark.moving; NumberAnimation { duration: Style.duration(220); easing.type: Easing.OutCubic } }

      // The two compound paths punch the pilot's eyes and the
      // row of windows through to the real background, even on glass bars.
      Shape {
        anchors.fill: parent
        preferredRendererType: Shape.CurveRenderer
        ShapePath {
          strokeColor: "transparent"
          strokeWidth: 0
          fillColor: mark.ink
          fillRule: ShapePath.OddEvenFill
          PathSvg {
            path: "M4.7 8 C5 3.2 7.6 0.8 12 0.8 C16.4 0.8 19 3.2 19.3 8 Q12 6 4.7 8 Z"
              + (mark.awake
                ? " M8 4 A1.25 1.65 0 1 0 10.5 4 A1.25 1.65 0 1 0 8 4 Z"
                + " M13.5 4 A1.25 1.65 0 1 0 16 4 A1.25 1.65 0 1 0 13.5 4 Z"
                : " M7.6 3.8 Q9.2 5 10.8 3.8 L10.8 5.2 Q9.2 6.6 7.6 5.2 Z"
                + " M13.2 3.8 Q14.8 5 16.4 3.8 L16.4 5.2 Q14.8 6.6 13.2 5.2 Z")
          }
        }
        ShapePath {
          strokeColor: "transparent"
          strokeWidth: 0
          fillColor: mark.ink
          fillRule: ShapePath.OddEvenFill
          PathSvg {
            path: "M0.2 11.8 C0.2 7.5 23.8 7.5 23.8 11.8 C23.8 13.6 17 15.6 12 15.6 C7 15.6 0.2 13.6 0.2 11.8 Z"
              + (mark.detailed
                ? " M3 11.7 a1 1 0 1 0 2 0 a1 1 0 1 0 -2 0"
                + " M6.7 12.1 a1.1 1.1 0 1 0 2.2 0 a1.1 1.1 0 1 0 -2.2 0"
                + " M10.7 12.3 a1.3 1.3 0 1 0 2.6 0 a1.3 1.3 0 1 0 -2.6 0"
                + " M15.1 12.1 a1.1 1.1 0 1 0 2.2 0 a1.1 1.1 0 1 0 -2.2 0"
                + " M19 11.7 a1 1 0 1 0 2 0 a1 1 0 1 0 -2 0"
                : " M4 11.8 a1.4 1.2 0 1 0 2.8 0 a1.4 1.2 0 1 0 -2.8 0"
                + " M10.4 12.2 a1.6 1.4 0 1 0 3.2 0 a1.6 1.4 0 1 0 -3.2 0"
                + " M17.2 11.8 a1.4 1.2 0 1 0 2.8 0 a1.4 1.2 0 1 0 -2.8 0")
          }
        }
      }
    }

    // A four-point star sits in the space above the lowered wing.
    Shape {
      id: star
      x: 0.3
      y: mark.awake ? 0.5 : 3.8
      width: 5
      height: 5
      preferredRendererType: Shape.CurveRenderer
      visible: mark.detailed || !mark.awake
      // Give the pilot a little acknowledgement when the guest count changes.
      Connections {
        target: mark
        function onClientsChanged() {
          if (mark.detailed && mark.flying && mark.moving) twinkle.restart()
        }
      }
      NumberAnimation {
        id: twinkle
        target: star
        property: "rotation"
        from: -90
        to: 0
        duration: Style.duration(260)
        easing.type: Easing.OutCubic
      }
      ShapePath {
        strokeWidth: 0
        strokeColor: "transparent"
        fillColor: mark.flying ? mark.signalColor : mark.ink
        PathSvg { path: "M2.5 0 Q2.8 2.2 5 2.5 Q2.8 2.8 2.5 5 Q2.2 2.8 0 2.5 Q2.2 2.2 2.5 0" }
      }
    }

    Repeater {
      model: 3
      Item {
        id: beam
        required property int index
        readonly property int side: index - 1
        // At bar size, a ray looks too much like a dot. Once a device
        // joins, give the whole lower row to evenly spaced lights.
        readonly property bool countRow: !mark.detailed && mark.lights > 0
        readonly property bool joined: countRow || mark.lights >= [2, 1, 3][index]
        x: countRow ? 12 + (index - (mark.lights - 1) / 2) * 8 : 12 + side * 5.5
        y: countRow ? 20.8 : 17.5 - Math.abs(side)
        rotation: countRow ? 0 : -side * 26
        visible: mark.awake && (!countRow || index < mark.lights)
        opacity: mark.launching ? 0.6 : 1
        SequentialAnimation on scale {
          running: mark.launching && mark.moving
          loops: Animation.Infinite
          PauseAnimation { duration: Style.duration(beam.index * 90) }
          NumberAnimation { from: 1; to: 0.3; duration: Style.duration(170); easing.type: Easing.OutCubic }
          NumberAnimation { to: 1; duration: Style.duration(210); easing.type: Easing.OutCubic }
          PauseAnimation { duration: Style.duration((2 - beam.index) * 90) }
          onStopped: beam.scale = 1
        }
        Shape {
          visible: !beam.joined
          preferredRendererType: Shape.CurveRenderer
          ShapePath {
            strokeColor: mark.signalColor
            strokeWidth: mark.detailed ? 1.8 : 2.7
            capStyle: ShapePath.RoundCap
            startX: 0
            startY: 1
            PathLine { x: 0; y: mark.launching ? 2 : 4.6 }
          }
        }
        Shape {
          y: beam.countRow ? 0 : 3.8
          scale: beam.countRow ? 1.45 : 1
          transformOrigin: Item.TopLeft
          preferredRendererType: Shape.CurveRenderer
          visible: beam.joined
          ShapePath {
            strokeWidth: 0
            strokeColor: "transparent"
            fillColor: mark.signalColor
            PathSvg { path: "M-2.2 0 a2.2 2.2 0 1 0 4.4 0 a2.2 2.2 0 1 0 -4.4 0" }
          }
        }
      }
    }
  }
}
