import QtQuick
import QtQuick.Controls
import Quickshell
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model
import "ServiceLink.js" as ServiceLink

// Screen Recorder bar widget, one per monitor. The recording itself, its
// timer, pause bookkeeping, start options and IPC target belong to the
// plugin's service (Service.qml); this widget shows them on the bar and in
// its keyboard panel and hands every action back to the service.
Panel {
  id: root
  moduleName: "io.github.ltecosta.screen-recorder"
  manageIpc: false

  // Previews only (offscreen renders, `omarchy agent look plugin --set`):
  // `preview` names a made-up state the widget shows in place of the
  // service's (idle, idle-empty, countdown, recording, paused, recording-av,
  // wf-recorder, error); `previewOpen` shows the panel without opening it.
  property string preview: ""
  property bool previewOpen: false

  // The shell's answer under the built-in bar; under a replacement bar, whose
  // shell has no plugin services, the service ServiceLink.js holds.
  readonly property var shellService: bar && bar.shell && typeof bar.shell.serviceFor === "function"
    ? bar.shell.serviceFor(moduleName) : null
  property var linkedService: null
  readonly property var liveService: shellService ? shellService : linkedService
  readonly property var service: preview !== "" ? previewService(preview) : liveService
  // Kept so the same function can be unsubscribed.
  property var serviceListener: null
  // Identifies this widget's panel in the service's count of open panels.
  readonly property string instanceKey: String(Math.random()).slice(2) + "-" + Date.now()

  // Until the service is there, a neutral idle state that offers nothing.
  readonly property bool ready: service !== null
  readonly property var status: service && service.status ? service.status : Model.idleStatus()
  readonly property var options: service && service.options ? service.options : Model.defaultOptions()
  readonly property string mode: service && service.mode ? service.mode : "idle"
  readonly property real recordedMs: service ? Number(service.recordedMs) || 0 : 0
  readonly property int countdownLeft: service ? Number(service.countdownLeft) || 0 : 0
  readonly property bool busy: !!(service && service.busy)
  readonly property bool recording: mode === "recording" || mode === "paused"
  readonly property bool canPause: recording && status.canPause === true
  readonly property bool controlsEnabled: ready && !busy
  readonly property bool microphoneMuted: !!(service && service.microphoneMuted)
  readonly property bool microphoneAvailable: !!(service && service.microphoneAvailable)
  readonly property bool hasWebcam: !!(service && service.hasWebcam)
  readonly property string message: service && service.message ? String(service.message) : ""
  readonly property bool messageIsError: !!(service && service.messageIsError)

  readonly property bool panelOpen: opened || previewOpen
  // Active while a countdown, a recording or a discard is under way. A host
  // that hides its widgets until hovered, such as an indicators group with a
  // tray section, reads this to keep the widget showing meanwhile.
  readonly property bool active: mode !== "idle"
  readonly property bool showWhenIdle: setting("showWhenIdle", true) !== false
  readonly property bool barVertical: bar ? bar.vertical === true : false
  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color dim: Qt.darker(foreground, 1.4)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  readonly property string glyph: mode === "countdown" ? "\u{F051B}"
    : (mode === "recording" ? "\u{F044A}" : (mode === "paused" ? "\u{F03E4}" : "\u{F0EC2}"))
  readonly property color modeColor: mode === "recording" ? urgent
    : (mode === "countdown" ? Commons.Color.accent : (mode === "paused" ? dim : foreground))
  // The clock in the language's digits, like every other number the panel shows.
  readonly property string clockText: localDigits(Model.clock(recordedMs))
  // The figures after the bar glyph; none while idle and on a vertical bar.
  // The bar always draws in Omarchy's monospace font (Style.font.family, the
  // `monospace` alias), whose figures are all one width, so the clock never
  // changes width as its digits tick; it widens only when it gains a place,
  // at 10:00 and 1:00:00.
  readonly property string barLabel: barVertical ? ""
    : (mode === "countdown" ? Commons.I18n.formatNumber(countdownLeft) : (recording ? clockText : ""))
  // The audio a recording takes, or the start options would take: both, desktop, microphone or none.
  readonly property string audioKey: audioKeyOf(recording ? status.desktopAudio : options.desktopAudio,
    recording ? status.microphone : options.microphone)
  readonly property var tiles: tilesFor(mode)
  // The footer's actions in this mode, in order.
  readonly property var footerKeys: mode === "countdown" ? ["cancel"]
    : (recording ? ["pause", "stop", "discard"] : ["region", "fullscreen"])

  property bool cursorActive: false
  property var cursorItem: null
  // Discard asks twice: the first press arms it for a few seconds.
  property bool discardArmed: false

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // ---------- Formatting ----------

  function sizeText(bytes) {
    if (!(bytes > 0)) return strings.t("none")
    var parts = Model.sizeParts(bytes)
    return strings.t("size").arg(Commons.I18n.formatNumber(parts.value, parts.decimals)).arg(parts.unit)
  }

  // Each figure of a formatted text (a clock) through I18n.formatNumber, so
  // Arabic or Persian read their own digits throughout.
  function localDigits(text) {
    return String(text).replace(/[0-9]/g, function(digit) { return Commons.I18n.formatNumber(Number(digit)) })
  }

  function delayText(seconds) {
    return seconds > 0 ? strings.t("seconds").arg(Commons.I18n.formatNumber(seconds)) : strings.t("off")
  }

  function audioKeyOf(desktop, microphone) {
    return desktop && microphone ? "both" : (desktop ? "desktop" : (microphone ? "microphone" : "none"))
  }

  function heroMeta() {
    if (!ready) return strings.t("hero.connecting")
    if (mode === "countdown") return strings.t("hero.countdown").arg(Commons.I18n.formatNumber(countdownLeft))
    if (mode === "recording") return strings.t("hero.recording").arg(strings.t("audio." + audioKey))
    if (mode === "paused") return strings.t("hero.paused")
    return strings.t("hero.idle")
  }

  function tooltip() {
    if (mode === "countdown") return strings.t("tooltip.countdown").arg(Commons.I18n.formatNumber(countdownLeft))
    if (mode === "paused") return strings.t("tooltip.paused").arg(clockText)
    if (mode === "recording")
      return strings.t(canPause ? "tooltip.recording" : "tooltip.recordingNoPause").arg(clockText)
    return strings.t("tooltip.idle")
  }

  function tilesFor(current) {
    if (current === "recording" || current === "paused") {
      return [
        { value: clockText, label: strings.t("tile.time"), alert: current === "recording", tooltip: "" },
        { value: sizeText(status.bytes), label: strings.t("tile.size"), alert: false, tooltip: "" },
        { value: sizeText(Model.bytesPerMinute(status.bytes, recordedMs)), label: strings.t("tile.rate"), alert: false,
          tooltip: strings.t("tile.rate.tooltip") },
        { value: sizeText(status.freeBytes), label: strings.t("tile.free"), alert: false,
          tooltip: status.outputDir !== "" ? strings.t("tile.free.tooltip").arg(status.outputDir) : "" }
      ]
    }
    return [
      { value: status.last !== "" ? sizeText(status.lastBytes) : strings.t("none"), label: strings.t("tile.last"), alert: false,
        tooltip: strings.t("tile.last.tooltip") },
      { value: sizeText(status.freeBytes), label: strings.t("tile.free"), alert: false,
        tooltip: status.outputDir !== "" ? strings.t("tile.free.tooltip").arg(status.outputDir) : "" },
      { value: ready ? strings.t("audio.short." + audioKey) : strings.t("none"), label: strings.t("tile.audio"), alert: false,
        tooltip: ready ? strings.t("audio." + audioKey) : "" },
      { value: ready ? delayText(options.countdown) : strings.t("none"), label: strings.t("tile.delay"), alert: false,
        tooltip: strings.t("tile.delay.tooltip") }
    ]
  }

  // ---------- Actions ----------

  // The service's IPC target stands in while no service is reachable.
  function ipc(args) { Quickshell.execDetached(["omarchy-shell", moduleName].concat(args)) }

  function reportPanel() { if (liveService) liveService.reportPanel(instanceKey, opened) }

  // The panel closes first, so it neither covers the region picker nor
  // shows in the recording.
  function startRecording(fullscreen) {
    if (busy || mode !== "idle") return
    close()
    if (service) service.start(fullscreen)
    else ipc([fullscreen ? "startFullscreen" : "start"])
  }

  function stopRecording() {
    if (!recording) return
    if (service) service.stop()
    else ipc(["stop"])
  }

  function togglePause() {
    if (!canPause || busy) return
    if (service) service.togglePause()
    else ipc(["togglePause"])
  }

  function cancelCountdown() {
    if (mode !== "countdown") return
    if (service) service.cancelCountdown()
    else ipc(["cancel"])
  }

  function discardRecording() {
    if (!recording || busy || !service) return
    if (!discardArmed) {
      discardArmed = true
      discardTimer.restart()
      return
    }
    discardArmed = false
    discardTimer.stop()
    service.discard()
  }

  function setOption(name, value) { if (controlsEnabled) service.setOption(name, value) }

  // The countdown steps through Off, 3, 5 and 10 s without wrapping.
  readonly property var countdowns: [0, 3, 5, 10]
  function stepCountdown(direction) {
    var index = countdowns.indexOf(options.countdown) + direction
    if (index >= 0 && index < countdowns.length) setOption("countdown", countdowns[index])
  }

  function openFolder() { if (service) service.openFolder() }
  function openLast() { if (service && status.last !== "") service.openLast() }
  function toggleMicrophone() { if (controlsEnabled && microphoneAvailable) service.toggleMicrophoneMute() }
  function resizeWebcam(direction) { if (controlsEnabled) service.resizeWebcam(direction < 0 ? "smaller" : "larger") }

  function textKey(value) {
    var key = value.toLowerCase()
    if (mode === "countdown") {
      if (key === "c") cancelCountdown()
    } else if (recording) {
      if (key === "p") togglePause()
      else if (key === "s") stopRecording()
      else if (key === "d") discardRecording()
      else if (key === "o") openFolder()
      else if (key === "m" && status.microphone) toggleMicrophone()
    } else {
      if (key === "r") startRecording(false)
      else if (key === "f") startRecording(true)
      else if (key === "o") { if (status.last !== "") openLast(); else openFolder() }
    }
  }

  // ---------- Keyboard cursor ----------
  // Every visible item that defines keyboardEnabled and keyboardActivate is a
  // stop, in declaration order; h/l call keyboardAdjust when it has one.
  function navigationItems() {
    var items = []
    collect(body, items)
    collect(footerArea, items)
    return items
  }

  function collect(item, items) {
    if (!item || item.visible !== true) return
    if (item.keyboardEnabled !== undefined && typeof item.keyboardActivate === "function") {
      if (item.keyboardEnabled === true) items.push(item)
      return
    }
    for (var i = 0; i < item.children.length; i++) collect(item.children[i], items)
  }

  function setCursor(item) {
    if (!item || item.keyboardEnabled !== true) return
    cursorActive = true
    cursorItem = item
  }

  function resetCursor() {
    cursorActive = false
    cursorItem = null
    scroller.contentY = 0
  }

  function moveCursor(dx, dy) {
    var items = navigationItems()
    if (!items.length) return
    if (dy === 0) {
      if (cursorActive && cursorItem && typeof cursorItem.keyboardAdjust === "function") cursorItem.keyboardAdjust(dx)
      return
    }
    if (!cursorActive || items.indexOf(cursorItem) < 0) {
      setCursor(dy < 0 ? items[items.length - 1] : items[0])
      return
    }
    var next = Math.max(0, Math.min(items.length - 1, items.indexOf(cursorItem) + dy))
    setCursor(items[next])
    scrollIntoView(items[next])
  }

  function inContent(item) {
    for (var parentItem = item; parentItem; parentItem = parentItem.parent)
      if (parentItem === body) return true
    return false
  }

  function scrollIntoView(item) {
    Qt.callLater(function() {
      if (!item || !root.inContent(item)) return
      var top = item.mapToItem(scroller.contentItem, 0, 0).y
      var margin = Style.space(6)
      if (top < scroller.contentY + margin) scroller.contentY = Math.max(0, top - margin)
      else if (top + item.height > scroller.contentY + scroller.height - margin)
        scroller.contentY = Math.min(Math.max(0, scroller.contentHeight - scroller.height),
          top + item.height + margin - scroller.height)
    })
  }

  // A mode change rebuilds the panel's rows; the cursor stays only on a stop
  // that is still there.
  function keepCursor() {
    Qt.callLater(function() {
      if (!root.cursorActive) return
      var items = root.navigationItems()
      if (items.indexOf(root.cursorItem) >= 0) return
      root.cursorItem = items.length ? items[0] : null
      if (!root.cursorItem) root.cursorActive = false
    })
  }

  // ---------- Previews ----------

  function previewService(name) {
    var now = Date.now()
    var running = ["recording", "paused", "recording-av", "wf-recorder"].indexOf(name) >= 0
    var status = Model.idleStatus()
    status.ok = true
    status.outputDir = "/home/user/Videos"
    status.freeBytes = 234500000000
    if (name !== "idle-empty") {
      status.last = "/home/user/Videos/screenrecording-2026-12-06_13-20-11.mp4"
      status.lastBytes = 48200000
    }
    if (running) {
      status.recording = true
      status.pid = 4242
      status.startTicks = 1000
      status.backend = name === "wf-recorder" ? "wf-recorder" : "gpu-screen-recorder"
      status.canPause = status.backend === "gpu-screen-recorder"
      status.elapsed = 247
      status.file = "/home/user/Videos/screenrecording-2026-12-06_13-41-02.mp4"
      status.bytes = 61400000
      status.desktopAudio = true
      status.microphone = name === "recording-av"
      status.webcam = name === "recording-av"
    }
    var pause = Model.emptyPause(Model.recordingKey(status))
    if (name === "paused") pause = Model.pausedAt(pause, now)
    var countdown = name === "countdown" ? 3 : 0
    var none = function() {}
    return {
      status: status,
      options: Model.normalizeOptions({ desktopAudio: true, microphone: name === "recording-av", webcam: false, countdown: 3 }),
      pause: pause,
      mode: Model.mode(status, pause, countdown),
      recordedMs: running ? 247000 : 0,
      countdownLeft: countdown,
      busy: false,
      message: name === "error" ? strings.t("preview.error") : "",
      messageIsError: name === "error",
      microphoneMuted: false,
      microphoneAvailable: true,
      hasWebcam: true,
      openPanels: 0,
      reportPanel: none, forgetPanel: none, refresh: none, start: none, cancelCountdown: none, stop: none,
      togglePause: none, discard: none, setOption: none, cycleCountdown: none, toggleMicrophoneMute: none,
      resizeWebcam: none, openFolder: none, openLast: none
    }
  }

  // ---------- Lifecycle ----------

  visible: mode !== "idle" || showWhenIdle || panelOpen
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  onOpenedChanged: {
    resetCursor()
    discardArmed = false
    reportPanel()
  }
  onModeChanged: {
    if (mode !== "recording" && mode !== "paused") discardArmed = false
    keepCursor()
  }
  onLiveServiceChanged: reportPanel()
  Component.onCompleted: {
    serviceListener = function(next) { root.linkedService = next }
    ServiceLink.subscribe(serviceListener)
    linkedService = ServiceLink.current()
  }
  Component.onDestruction: {
    ServiceLink.unsubscribe(serviceListener)
    if (liveService) liveService.forgetPanel(instanceKey)
  }

  Timer {
    id: discardTimer
    interval: 4000
    onTriggered: root.discardArmed = false
  }

  BarClockButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.glyph
    labelText: root.barLabel
    tooltipText: root.tooltip()
    active: root.mode === "recording" || root.mode === "countdown"
    activeColor: root.mode === "countdown" ? Commons.Color.accent : root.urgent
    dimmed: root.mode === "paused"
    onPressed: function(buttonCode) {
      if (buttonCode === Qt.MiddleButton) root.togglePause()
      else if (buttonCode === Qt.RightButton) {
        if (root.recording) root.stopRecording()
        else if (root.mode === "countdown") root.cancelCountdown()
        else root.startRecording(false)
      } else root.toggle()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.panelOpen
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(420))
    contentHeight: panel.fittedContentHeight(body.implicitHeight + Style.space(10) + footerArea.implicitHeight, Style.space(720))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onMoveRequested: function(dx, dy) { root.moveCursor(dx, dy) }
      onActivateRequested: if (root.cursorActive && root.cursorItem) root.cursorItem.keyboardActivate()
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(value, _modifiers) { root.textKey(value) }

      Flickable {
        id: scroller
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: footerArea.top
        anchors.bottomMargin: Style.space(10)
        contentWidth: width
        contentHeight: body.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        Column {
          id: body
          width: scroller.width
          spacing: Style.space(10)

          PanelHero {
            width: parent.width
            title: strings.t("title")
            meta: root.heroMeta()
            foreground: root.foreground
            fontFamily: root.fontFamily
            iconOpacity: root.ready ? 1.0 : 0.55
            iconComponent: Component {
              Text {
                textFormat: Text.PlainText
                text: root.glyph
                color: root.modeColor
                font.family: root.fontFamily
                font.pixelSize: Style.font.display
              }
            }
          }

          Text {
            textFormat: Text.PlainText
            visible: text !== ""
            width: parent.width
            text: root.message
            color: root.messageIsError ? root.urgent : root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.WordWrap
          }

          // ---------- Readings ----------
          Row {
            id: tileRow
            visible: root.mode !== "countdown"
            width: parent.width
            spacing: Style.space(6)
            // Whole pixels, the last tile taking the remainder, so every border lands on the grid.
            readonly property real tileWidth: Math.floor((width - spacing * 3) / 4)

            Repeater {
              model: 4
              delegate: StatTile {
                required property int index
                readonly property var tile: root.tiles[index]
                width: index < 3 ? tileRow.tileWidth : tileRow.width - 3 * (tileRow.tileWidth + tileRow.spacing)
                value: tile.value
                label: tile.label
                tooltipText: tile.tooltip
                alert: tile.alert
                alertColor: root.urgent
                foreground: root.foreground
                fontFamily: root.fontFamily
              }
            }
          }

          // ---------- Countdown ----------
          Column {
            visible: root.mode === "countdown"
            width: parent.width
            spacing: Style.space(4)
            topPadding: Style.space(8)
            bottomPadding: Style.space(8)

            Text {
              textFormat: Text.PlainText
              width: parent.width
              horizontalAlignment: Text.AlignHCenter
              text: Commons.I18n.formatNumber(root.countdownLeft)
              color: Commons.Color.accent
              font.family: root.fontFamily
              font.pixelSize: Style.font.displayLarge * 2
              font.bold: true
            }

            Text {
              textFormat: Text.PlainText
              width: parent.width
              horizontalAlignment: Text.AlignHCenter
              text: strings.t("countdown.caption")
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.WordWrap
            }
          }

          // ---------- Recording: file ----------
          Column {
            visible: root.recording
            width: parent.width
            spacing: Style.space(4)

            SectionHeader {
              text: strings.t("section.file")
              // The recorder Omarchy picked: gpu-screen-recorder, or wf-recorder, which cannot pause.
              meta: root.status.backend
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            PanelRow {
              id: fileRow
              title: root.status.file !== "" ? Model.fileName(root.status.file) : strings.t("file.unknown")
              detail: root.status.outputDir
              readonly property bool keyboardEnabled: visible
              function keyboardActivate() { root.openFolder() }
              onClicked: root.openFolder()

              PanelActionButton {
                iconText: "\u{F0770}"
                tooltipText: strings.t("file.folder")
                foreground: root.foreground
                fontFamily: root.fontFamily
                onHovered: function(on) { if (on) root.setCursor(fileRow) }
                onClicked: root.openFolder()
              }
            }
          }

          // ---------- Recording: audio ----------
          Column {
            visible: root.recording && root.status.microphone === true
            width: parent.width
            spacing: Style.space(4)

            SectionHeader {
              text: strings.t("section.audio")
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            PanelSwitch {
              title: strings.t("mic.title")
              detail: !root.microphoneAvailable ? strings.t("mic.none")
                : (root.microphoneMuted ? strings.t("mic.muted") : strings.t("mic.live"))
              enabled: root.controlsEnabled && root.microphoneAvailable
              checked: root.microphoneAvailable && !root.microphoneMuted
              onToggled: root.toggleMicrophone()
            }
          }

          // ---------- Recording: webcam ----------
          Column {
            visible: root.recording && root.status.webcam === true
            width: parent.width
            spacing: Style.space(4)

            SectionHeader {
              text: strings.t("section.webcam")
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            PanelStepper {
              title: strings.t("webcam.title")
              detail: strings.t("webcam.detail")
              decreaseTooltip: strings.t("webcam.smaller")
              increaseTooltip: strings.t("webcam.larger")
              // Enter, like l, makes the overlay larger.
              onActivated: root.resizeWebcam(1)
              enabled: root.controlsEnabled
              onAdjust: function(direction) { root.resizeWebcam(direction) }
            }
          }

          // ---------- Idle: start options ----------
          Column {
            visible: root.mode === "idle"
            width: parent.width
            spacing: Style.space(4)

            SectionHeader {
              text: strings.t("section.options")
              meta: strings.t("section.options.meta")
              metaTooltip: strings.t("section.options.tooltip")
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            PanelSwitch {
              title: strings.t("option.desktopAudio")
              detail: strings.t("option.desktopAudio.detail")
              enabled: root.controlsEnabled
              checked: root.options.desktopAudio === true
              onToggled: root.setOption("desktopAudio", !root.options.desktopAudio)
            }

            PanelSwitch {
              title: strings.t("option.microphone")
              detail: root.ready && !root.microphoneAvailable ? strings.t("mic.none") : strings.t("option.microphone.detail")
              enabled: root.controlsEnabled
              checked: root.options.microphone === true
              onToggled: root.setOption("microphone", !root.options.microphone)
            }

            PanelSwitch {
              visible: root.hasWebcam
              title: strings.t("option.webcam")
              detail: strings.t("option.webcam.detail")
              enabled: root.controlsEnabled
              checked: root.options.webcam === true
              onToggled: root.setOption("webcam", !root.options.webcam)
            }

            PanelStepper {
              title: strings.t("option.countdown")
              detail: strings.t("option.countdown.detail")
              valueText: root.delayText(root.options.countdown)
              decreaseTooltip: strings.t("option.countdown.shorter")
              increaseTooltip: strings.t("option.countdown.longer")
              canDecrease: root.options.countdown > 0
              canIncrease: root.options.countdown < 10
              enabled: root.controlsEnabled
              onAdjust: function(direction) { root.stepCountdown(direction) }
              onActivated: if (root.controlsEnabled) root.service.cycleCountdown()
            }
          }

          // ---------- Idle: last recording ----------
          Column {
            visible: root.mode === "idle" && root.ready
            width: parent.width
            spacing: Style.space(4)

            SectionHeader {
              text: strings.t("section.last")
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            PanelRow {
              id: lastRow
              readonly property bool hasLast: root.status.last !== ""
              title: hasLast ? Model.fileName(root.status.last) : strings.t("last.none")
              detail: hasLast ? strings.t("last.detail").arg(root.sizeText(root.status.lastBytes)).arg(root.status.outputDir)
                : root.status.outputDir
              readonly property bool keyboardEnabled: visible
              function keyboardActivate() { if (hasLast) root.openLast(); else root.openFolder() }
              onClicked: keyboardActivate()

              PanelActionButton {
                visible: lastRow.hasLast
                iconText: "\u{F040A}"
                tooltipText: strings.t("last.open")
                foreground: root.foreground
                fontFamily: root.fontFamily
                onHovered: function(on) { if (on) root.setCursor(lastRow) }
                onClicked: root.openLast()
              }

              PanelActionButton {
                iconText: "\u{F0770}"
                tooltipText: strings.t("last.folder")
                foreground: root.foreground
                fontFamily: root.fontFamily
                onHovered: function(on) { if (on) root.setCursor(lastRow) }
                onClicked: root.openFolder()
              }
            }
          }
        }
      }

      // Always in view below the content: the mode's actions as equal-width buttons.
      Column {
        id: footerArea
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        spacing: Style.space(10)

        PanelSeparator { foreground: root.foreground }

        Row {
          id: footerActions
          width: parent.width
          spacing: Style.space(6)
          readonly property int count: Math.max(1, root.footerKeys.length)
          // Whole pixels, the last button taking the remainder.
          readonly property real buttonWidth: Math.floor((width - spacing * (count - 1)) / count)
          readonly property real lastWidth: width - (count - 1) * (buttonWidth + spacing)

          PanelButton {
            key: "region"
            text: strings.t("action.region")
            tooltipText: strings.t("action.region.tooltip")
            iconText: "\u{F0A6D}"
            available: root.controlsEnabled
            onActivated: root.startRecording(false)
          }

          PanelButton {
            key: "fullscreen"
            text: strings.t("action.fullscreen")
            tooltipText: strings.t("action.fullscreen.tooltip")
            iconText: "\u{F0379}"
            available: root.controlsEnabled
            onActivated: root.startRecording(true)
          }

          PanelButton {
            key: "pause"
            text: root.mode === "paused" ? strings.t("action.resume") : strings.t("action.pause")
            tooltipText: root.mode === "paused" ? strings.t("action.resume.tooltip") : strings.t("action.pause.tooltip")
            iconText: root.mode === "paused" ? "\u{F040A}" : "\u{F03E4}"
            available: root.canPause && !root.busy
            unavailableText: root.recording && !root.canPause ? strings.t("action.pause.unavailable") : ""
            onActivated: root.togglePause()
          }

          PanelButton {
            key: "stop"
            text: strings.t("action.stop")
            tooltipText: strings.t("action.stop.tooltip")
            iconText: "\u{F04DB}"
            available: root.recording
            onActivated: root.stopRecording()
          }

          PanelButton {
            key: "discard"
            text: root.discardArmed ? strings.t("action.confirmDiscard") : strings.t("action.discard")
            tooltipText: root.discardArmed ? strings.t("action.confirmDiscard.tooltip") : strings.t("action.discard.tooltip")
            iconText: "\u{F0A7A}"
            foreground: root.discardArmed ? root.urgent : root.foreground
            available: root.controlsEnabled && root.recording
            onActivated: root.discardRecording()
          }

          PanelButton {
            key: "cancel"
            text: strings.t("action.cancel")
            tooltipText: strings.t("action.cancel.tooltip")
            iconText: "\u{F0156}"
            onActivated: root.cancelCountdown()
          }
        }
      }
    }
  }

  // A footer action, shown when the mode lists its `key` (footerKeys).
  component PanelButton: FooterButton {
    id: action
    property string key: ""
    visible: root.footerKeys.indexOf(key) >= 0
    width: root.footerKeys.indexOf(key) === root.footerKeys.length - 1 ? footerActions.lastWidth : footerActions.buttonWidth
    cursorItem: root.cursorItem
    foreground: root.foreground
    fontFamily: root.fontFamily
    onPointerEntered: root.setCursor(action)
  }

  // A row with actions on its right; the instance says what Enter does.
  component PanelRow: SettingRow {
    id: panelRow
    foreground: root.foreground
    fontFamily: root.fontFamily
    hasCursor: root.cursorItem === panelRow
    onPointerEntered: root.setCursor(panelRow)
  }

  component PanelSwitch: SwitchRow {
    id: switchRow
    foreground: root.foreground
    fontFamily: root.fontFamily
    hasCursor: root.cursorItem === switchRow
    onPointerEntered: root.setCursor(switchRow)
  }

  component PanelStepper: StepperRow {
    id: stepper
    foreground: root.foreground
    fontFamily: root.fontFamily
    hasCursor: root.cursorItem === stepper
    onPointerEntered: root.setCursor(stepper)
  }
}
