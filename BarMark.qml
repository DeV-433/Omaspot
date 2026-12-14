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

    Shape {
      anchors.fill: parent
      preferredRendererType: Shape.CurveRenderer
      opacity: mark.live ? 1 : mark.busy ? 0.75 : 0.58
      Behavior on opacity { enabled: mark.moving; NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic } }
      ShapePath {
        fillColor: "transparent"
        strokeColor: mark.ink
        strokeWidth: mark.count === 3 ? 2.8 : 3.3
        capStyle: ShapePath.RoundCap
        PathSvg {
          path: mark.count === 3
            ? "M4 5 Q-1 12 4 19 M20 5 Q25 12 20 19"
            : "M5 5 A10 10 0 0 0 5 19 M19 5 A10 10 0 0 1 19 19"
        }
      }
    }

    Shape {
      id: signalMark
      anchors.fill: parent
      preferredRendererType: Shape.CurveRenderer
      RotationAnimation on rotation {
        running: mark.busy && mark.moving
        from: 0
        to: 180
        loops: Animation.Infinite
        duration: Style.duration(800)
        easing.type: Easing.Linear
        onStopped: signalMark.rotation = 0
      }
      ShapePath {
        fillColor: "transparent"
        strokeColor: mark.live || mark.busy ? mark.signalColor : mark.ink
        strokeWidth: mark.count === 3 ? 3 : mark.live && mark.count === 0 ? 5.5 : 3.8
        capStyle: ShapePath.RoundCap
        PathSvg {
          path: mark.busy ? "M10 14 L14 10"
            : !mark.live ? "M9 12 H15"
            : mark.count === 0 ? "M12 11.95 V12.05"
            : mark.count === 1 ? "M12 7 V17"
            : mark.count === 2 ? "M9 10 V14 M15 7 V17"
            : "M7 10 V14 M12 6 V18 M17 10 V14"
        }
      }
    }
  }
}
