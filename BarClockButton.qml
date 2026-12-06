import QtQuick
import qs.Commons
import qs.Ui

// The bar button with its glyph before its label ("● 4:07"). The kit's
// BarIconButton always draws the label first; this is the same button with
// the same metrics, mirrored: it extends the same WidgetButton (hover,
// tooltip, press feedback, click registration, active and dimmed colours),
// sizes the glyph optically in an icon slot as BarIconButton does, and puts
// the label one gap after the glyph's ink. Without a label, or on a vertical
// bar, it is an icon slot like BarIconButton's.
WidgetButton {
  id: root

  property string labelText: ""
  property real slotSize: Style.bar.iconSlot
  property real opticalSize: Style.bar.iconCanvas
  readonly property real visualIconSize: Style.bar.iconSize
  readonly property real canvasSize: Math.max(visualIconSize, opticalSize)
  readonly property bool showsLabel: labelText !== "" && !vertical
  // The empty canvas either side of a full-size icon, and of this one.
  readonly property real labelInset: (canvasSize - visualIconSize) / 2
  readonly property real iconInset: (canvasSize - glyph.paintedWidth) / 2
  // What the label adds to the slot, in whole pixels so neighbours stay on
  // the pixel grid: a gap after the glyph's ink, the label, and the empty
  // canvas a full-size icon would leave on that side.
  readonly property real labelExtent: showsLabel ? Math.round(label.implicitWidth + Style.space(6) + labelInset - iconInset) : 0
  readonly property color inkColor: active && useActiveColor ? activeColor : foreground

  labelVisible: false
  hasVisualContent: text !== ""
  fontSize: Style.bar.iconFont
  fixedWidth: vertical ? -1 : slotSize + labelExtent
  fixedHeight: vertical ? slotSize : -1

  Item {
    id: content
    // Exact coordinates preserve the center of odd-width slots.
    x: (root.width - width) / 2
    y: (root.height - height) / 2
    scale: root.pressScale
    width: root.canvasSize + root.labelExtent
    height: root.canvasSize

    OpticalGlyph {
      id: glyph
      width: root.canvasSize
      height: root.canvasSize
      text: root.text
      fontFamily: root.fontFamily
      fontSize: root.fontSize
      paintedSize: root.visualIconSize
      color: root.inkColor
    }

    Text {
      id: label
      visible: root.showsLabel
      textFormat: Text.PlainText
      text: root.labelText
      font.family: root.fontFamily
      font.pixelSize: root.fontSize
      color: root.inkColor
      x: root.canvasSize - root.iconInset + Style.space(6)
      // The figures center on the icon, measured as OpticalGlyph measures.
      y: parent.height / 2 - (baselineOffset + (figureMetrics.tightBoundingRect.y + figureMetrics.tightBoundingRect.height / 2) / 100)
      renderType: Text.NativeRendering
    }

    TextMetrics {
      id: figureMetrics
      font.family: label.font.family
      font.pixelSize: label.font.pixelSize * 100
      text: "0"
    }
  }
}
