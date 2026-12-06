import QtQuick
import qs.Commons
import qs.Ui

// A setting stepped through a short list: title and description, then
// − value + on the right. h/l (Left/Right) and the buttons call adjust(-1|1)
// while canDecrease/canIncrease allow; Enter emits activated(). Without a
// valueText the two buttons stand alone (a size nudged smaller or larger).
SettingRow {
  id: row

  property string valueText: ""
  property bool canDecrease: true
  property bool canIncrease: true
  property string decreaseTooltip: ""
  property string increaseTooltip: ""
  readonly property bool keyboardEnabled: visible && enabled

  signal adjust(int direction)
  signal activated()

  function keyboardActivate() { if (row.enabled) row.activated() }
  function keyboardAdjust(direction) {
    if (row.enabled && (direction < 0 ? row.canDecrease : row.canIncrease)) row.adjust(direction < 0 ? -1 : 1)
  }

  opacity: enabled ? 1 : 0.5
  onClicked: keyboardActivate()

  PanelActionButton {
    iconText: "\u{F0374}"
    tooltipText: row.decreaseTooltip
    enabled: row.enabled && row.canDecrease
    foreground: row.foreground
    fontFamily: row.fontFamily
    onHovered: function(on) { if (on) row.pointerEntered() }
    onClicked: row.keyboardAdjust(-1)
  }

  Text {
    textFormat: Text.PlainText
    visible: row.valueText !== ""
    width: Style.space(56)
    anchors.verticalCenter: parent ? parent.verticalCenter : undefined
    horizontalAlignment: Text.AlignHCenter
    text: row.valueText
    color: row.foreground
    font.family: row.fontFamily
    font.pixelSize: Style.font.body
    font.bold: true
    elide: Text.ElideRight
  }

  PanelActionButton {
    iconText: "\u{F0415}"
    tooltipText: row.increaseTooltip
    enabled: row.enabled && row.canIncrease
    foreground: row.foreground
    fontFamily: row.fontFamily
    onHovered: function(on) { if (on) row.pointerEntered() }
    onClicked: row.keyboardAdjust(1)
  }
}
