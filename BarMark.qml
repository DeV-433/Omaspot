import QtQuick
import QtQuick.Shapes
import qs.Commons
import qs.Commons as Commons

// Two open arcs frame the signal. The space between them carries the state
// even on a monochrome bar or with animations disabled.
Rectangle {
  id: mark
  property string mode: "off"
  property int clients: 0
  property color ink: Commons.Color.foreground
  property color signalColor: ink
  property bool motionEnabled: true

  readonly property bool live: mode === "on"
  readonly property bool busy: mode === "busy"
  readonly property bool moving: visible && motionEnabled && Style.duration(180) > 0
  readonly property int count: live ? Math.min(3, Math.max(0, clients)) : 0

  // The shell uses the outer rectangle to keep the status slot stable.
  color: "transparent"
  clip: true
  Item {
    anchors.centerIn: parent
    width: 24
    height: 24
    scale: mark.width / 24

    // The 10.5-unit radius and 3-unit stroke share one 24-unit circle
    // across every client count. Only transitions turn the ring.
    Shape {
      id: ring
      anchors.fill: parent
      preferredRendererType: Shape.CurveRenderer
      opacity: mark.live || mark.busy ? 1 : 0.62
      Behavior on opacity {
        enabled: mark.moving
        NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic }
      }
      RotationAnimation on rotation {
        running: mark.busy && mark.moving
        from: 0
        to: 180
        loops: Animation.Infinite
        duration: Style.duration(900)
        easing.type: Easing.Linear
        onStopped: ring.rotation = 0
      }
      ShapePath {
        fillColor: "transparent"
        strokeColor: mark.ink
        strokeWidth: 3
        capStyle: ShapePath.RoundCap
        PathSvg {
          path: "M7.1 2.72 A10.5 10.5 0 0 0 7.1 21.28 M16.9 2.72 A10.5 10.5 0 0 1 16.9 21.28"
        }
      }
    }

    Shape {
      id: signalMark
      anchors.fill: parent
      preferredRendererType: Shape.CurveRenderer

      // A single short emphasis on a changed reading, no idle animation.
      Connections {
        target: mark
        function onCountChanged() {
          if (mark.live && mark.moving) emphasis.restart()
        }
      }
      NumberAnimation {
        id: emphasis
        target: signalMark
        property: "scale"
        from: 0.86
        to: 1
        duration: Style.duration(190)
        easing.type: Easing.OutCubic
      }
      ShapePath {
        fillColor: "transparent"
        strokeColor: mark.live || mark.busy ? mark.signalColor : mark.ink
        strokeWidth: !mark.live ? 4 : [6, 4, 3.5, 3][mark.count]
        capStyle: ShapePath.RoundCap
        PathSvg {
          path: mark.busy ? "M10 14 L14 10"
            : !mark.live ? "M9 12 H15"
            : mark.count === 0 ? "M12 11.95 V12.05"
            : mark.count === 1 ? "M12 8 V16"
            : mark.count === 2 ? "M9 10 V14 M15 8 V16"
            : "M7 10.5 V13.5 M12 7 V17 M17 10.5 V13.5"
        }
      }
    }
  }
}
