import QtQuick
import qs.Commons
import qs.Ui

// An on/off setting: title and description on the left, a switch the row
// owns on the right. A click, Enter or Space flips it; h/l turn it off and
// on. A disabled row is dimmed and skipped by the cursor.
SettingRow {
  id: row

  property bool checked: false
  property bool busy: false
  readonly property bool keyboardEnabled: visible && enabled

  signal toggled()

  function keyboardActivate() { if (row.enabled && !row.busy) row.toggled() }
  function keyboardAdjust(direction) { if (row.checked !== (direction > 0)) row.keyboardActivate() }

  opacity: enabled ? 1 : 0.5
  onClicked: keyboardActivate()

  ToggleSwitch {
    interactive: false
    checked: row.checked
    busy: row.busy
    foreground: row.foreground
  }
}
