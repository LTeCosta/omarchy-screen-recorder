import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Pipewire
import qs.Commons
import "Model.js" as Model
import "ServiceLink.js" as ServiceLink

// Screen Recorder service: the shell creates it once, however many monitors
// show the bar widget. It follows the recording Omarchy's
// omarchy-capture-screenrecording makes, keeps the clock that leaves out
// paused time, runs every action, and owns the plugin's IPC target. Widgets
// bind to its properties and call its functions; they reach it through
// bar.shell.serviceFor() under the built-in bar, and through ServiceLink.js
// under a replacement bar, whose shell does not hand out plugin services.
//
// While idle nothing is spawned: the recorder's pid file is read every two
// seconds, and `screen-recorder-ctl status` runs only when it changes, on an
// action, when a panel opens, and while a recording runs.
Scope {
  id: root

  readonly property string pluginId: "io.github.ltecosta.screen-recorder"
  readonly property string ctlPath: decodeURIComponent(String(Qt.resolvedUrl("screen-recorder-ctl")).replace(/^file:\/\//, ""))
  readonly property string runtimeDir: {
    var runtime = Quickshell.env("XDG_RUNTIME_DIR")
    return runtime ? String(runtime) : Model.stateDirectory(Quickshell.env("XDG_STATE_HOME"), Quickshell.env("HOME"), "").replace(/\/$/, "")
  }
  readonly property string pidPath: runtimeDir + "/omarchy-screenrecord-pid"
  readonly property string startingPath: runtimeDir + "/omarchy-screenrecord-starting"
  readonly property string stateDir: Model.stateDirectory(Quickshell.env("XDG_STATE_HOME"), Quickshell.env("HOME"), pluginId)
  readonly property string statePath: stateDir + "/state.json"

  // For widgets: read only.
  property var status: Model.idleStatus()
  property var options: Model.defaultOptions()
  property var pause: Model.emptyPause("")
  readonly property string mode: Model.mode(status, pause, countdownLeft)
  property real recordedMs: 0
  property int countdownLeft: 0
  readonly property bool busy: launching || stopping || acting
  property string message: ""
  property bool messageIsError: false
  readonly property var micSource: Pipewire.defaultAudioSource
  readonly property bool microphoneAvailable: micSource !== null
  // A virtual source has no PwNode.audio in Quickshell; its mute goes through
  // wpctl (UntypedInput), as the shell's own microphone widget does.
  readonly property bool micViaWpctl: UntypedInput.active
  readonly property bool microphoneMuted: micViaWpctl ? (!UntypedInput.known || UntypedInput.muted)
    : (micSource && micSource.audio ? micSource.audio.muted : true)
  property bool hasWebcam: false
  // { instanceKey: opened }, one entry per live widget.
  property var panels: ({})
  readonly property int openPanels: Model.openPanelCount(panels)

  // Internal.
  property string recordingKey: ""
  property real startedAt: 0
  // A start launched and not yet seen recording (the region picker may be up);
  // a stop sent and the recorder not yet gone; a pause or discard running.
  property bool launching: false
  property real launchedAt: 0
  property bool stopping: false
  property real stoppedAt: 0
  property bool acting: false
  property bool pendingFullscreen: false
  property var lastPidText: null
  property bool refreshAgain: false
  property bool stateDirReady: false
  property bool stateDirty: false
  // A re-enabled plugin briefly overlaps its old service; register the IPC
  // target only after the old one has released it.
  property bool ipcReady: false

  readonly property int launchGraceMs: 3000
  readonly property int launchLimitMs: 120000
  readonly property int stopLimitMs: 60000

  Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  function refresh() {
    if (statusProc.running) {
      refreshAgain = true
      return
    }
    refreshAgain = false
    statusProc.lastCode = -1
    statusProc.running = true
  }

  function reportPanel(key, opened) {
    var before = openPanels
    panels = Model.withPanel(panels, String(key), opened)
    if (before === 0 && openPanels > 0) {
      checkWebcam()
      refresh()
    }
  }

  function forgetPanel(key) { panels = Model.withoutPanel(panels, String(key)) }

  function start(fullscreen) {
    if (status.recording) {
      notice(strings.t("service.alreadyRecording", "A recording is already running"), true)
      return false
    }
    // omarchy-capture-screenrecording toggles: a second start while the
    // first is in its picker would cancel it.
    if (busy || countdownLeft > 0) return false
    if (options.countdown > 0) {
      pendingFullscreen = fullscreen === true
      countdownLeft = options.countdown
      return true
    }
    launch(fullscreen === true)
    return true
  }

  function cancelCountdown() {
    if (countdownLeft <= 0) return false
    countdownLeft = 0
    return true
  }

  function launch(fullscreen) {
    launching = true
    launchedAt = Date.now()
    Quickshell.execDetached(Model.startCommand(options, fullscreen))
  }

  // Omarchy's own stop finalizes the file and shows the "saved" notice; sent
  // during a start, it cancels that start.
  function stop() {
    if (countdownLeft > 0) return cancelCountdown()
    if (!status.recording && !launching) return false
    if (stopping || acting) return false
    stopping = true
    stoppedAt = Date.now()
    Quickshell.execDetached(["omarchy-capture-screenrecording", "--stop-recording"])
    return true
  }

  function togglePause() {
    if (!status.recording || busy) return false
    if (!status.canPause) {
      notice(strings.t("service.cannotPause", "wf-recorder cannot pause a recording"), true)
      return false
    }
    var key = recordingKey
    var wasPaused = mode === "paused"
    acting = true
    ctl.begin([ctlPath, "pause", String(status.pid), String(status.startTicks)], function(code, _out) {
      root.acting = false
      var outcome = Model.pauseOutcome(code)
      if (outcome === "toggled" && key === root.recordingKey) {
        var current = Model.pauseFor(root.pause, key)
        root.pause = wasPaused ? Model.resumedAt(current, Date.now()) : Model.pausedAt(current, Date.now())
        root.saveState()
        root.updateClock()
      } else if (outcome !== "toggled") {
        root.actionFailed(outcome)
      }
    })
    return true
  }

  function discard() {
    if (!status.recording || busy) return false
    acting = true
    ctl.begin([ctlPath, "discard", String(status.pid), String(status.startTicks)], function(code, _out) {
      root.acting = false
      var outcome = Model.discardOutcome(code)
      if (outcome === "discarded") {
        var text = strings.t("service.discarded", "Recording discarded; moved to the Trash")
        Quickshell.execDetached(["omarchy-notification-send", text])
        root.notice(text, false)
      } else {
        root.actionFailed(outcome)
      }
      root.pause = Model.emptyPause("")
      root.saveState()
      root.refresh()
    })
    return true
  }

  function actionFailed(outcome) {
    if (outcome === "cannotPause") notice(strings.t("service.cannotPause", "wf-recorder cannot pause a recording"), true)
    else if (outcome === "gone") notice(strings.t("service.recordingGone", "The recording has already ended"), true)
    else if (outcome === "trashFailed") notice(strings.t("service.trashFailed", "The recording ended, but it could not be moved to the Trash"), true)
    else notice(strings.t("service.actionFailed", "The recorder did not respond"), true)
    if (outcome !== "cannotPause") refresh()
  }

  function setOption(name, value) {
    var next = { desktopAudio: options.desktopAudio, microphone: options.microphone, webcam: options.webcam, countdown: options.countdown }
    if (["desktopAudio", "microphone", "webcam", "countdown"].indexOf(name) < 0) return false
    next[name] = value
    var normalized = Model.normalizeOptions(next)
    if (normalized[name] !== value) return false
    options = normalized
    saveState()
    return true
  }

  function cycleCountdown() { return setOption("countdown", Model.nextCountdown(options.countdown)) }

  function toggleMicrophoneMute() {
    if (micViaWpctl) {
      if (UntypedInput.known) UntypedInput.setMuted(!UntypedInput.muted)
    } else if (micSource && micSource.audio) {
      micSource.audio.muted = !micSource.audio.muted
    }
  }

  function resizeWebcam(step) {
    var checked = Model.webcamStep(step)
    if (checked === "" || !status.recording || !status.webcam) return false
    Quickshell.execDetached(["omarchy-capture-webcam-resize", checked])
    return true
  }

  function openFolder() {
    var dir = status.outputDir
    if (!dir) return false
    Quickshell.execDetached(["setsid", "uwsm-app", "--", "xdg-open", dir])
    return true
  }

  // As the "saved" notice's Open action does.
  function openLast() {
    if (!status.last) return false
    Quickshell.execDetached(["omaview", "open", status.last])
    return true
  }

  function checkWebcam() { if (!webcamProc.running) webcamProc.running = true }

  function notice(text, isError) {
    message = String(text || "")
    messageIsError = isError === true && message !== ""
    if (message !== "") messageTimer.restart()
  }

  function shellPanel(action) { Quickshell.execDetached(["omarchy-shell", "shell", action, pluginId]) }

  function stateIpc() { return JSON.stringify(Model.stateReport(status, pause, countdownLeft, recordedMs, options)) }

  function updateClock() {
    recordedMs = status.recording ? Model.lengthMs(startedAt, Date.now(), Model.pauseFor(pause, recordingKey)) : 0
  }

  function applyStatus(next) {
    // A failed read keeps what is known: dropping a running recording would
    // also drop its pause bookkeeping.
    if (!next.ok) return
    var now = Date.now()
    var key = Model.recordingKey(next)
    if (key !== recordingKey) {
      recordingKey = key
      startedAt = key !== "" ? Model.startedAt(now, next.elapsed) : 0
    }
    var kept = Model.pauseFor(pause, key)
    if (kept !== pause) {
      pause = kept
      saveState()
    }
    status = next
    if (next.recording) launching = false
    else stopping = false
    updateClock()
  }

  function pidTick() {
    pidFile.reload()
    var text = pidFile.text()
    if (text !== lastPidText) {
      lastPidText = text
      refresh()
    }
    var now = Date.now()
    if (launching) {
      startingFile.reload()
      var picking = startingFile.text() !== ""
      if (now - launchedAt > launchLimitMs || (!picking && now - launchedAt > launchGraceMs && !statusProc.running && !status.recording))
        launching = false
    }
    if (stopping && now - stoppedAt > stopLimitMs) stopping = false
  }

  function clockTick() {
    if (countdownLeft > 0) {
      countdownLeft--
      if (countdownLeft === 0 && !status.recording && !busy) launch(pendingFullscreen)
    }
    updateClock()
  }

  function saveState() {
    if (!stateDirReady) {
      stateDirty = true
      return
    }
    stateDirty = false
    stateFile.setText(Model.serializeState(options, pause))
  }

  Component.onCompleted: {
    var saved = Model.parseState(stateFile.text())
    options = saved.options
    pause = saved.pause
    ServiceLink.register(root)
    setup.begin(["mkdir", "-p", "-m", "0700", stateDir], function(code, _out) {
      // An existing directory keeps its mode through mkdir -p, so chmod follows.
      setup.begin(["chmod", "700", root.stateDir], function(chmodCode, _chmodOut) {
        root.stateDirReady = code === 0 && chmodCode === 0
        if (root.stateDirReady && root.stateDirty) root.saveState()
      })
    })
    checkWebcam()
    pidTick()
  }
  Component.onDestruction: ServiceLink.unregister(root)

  onOpenPanelsChanged: statusTimer.restart()

  PwObjectTracker { objects: root.micSource ? [root.micSource] : [] }

  Timer {
    interval: 150
    running: true
    onTriggered: root.ipcReady = true
  }

  ShellIpc {
    enabled: root.ipcReady
    target: root.pluginId
    function start(): void { root.start(false) }
    function startFullscreen(): void { root.start(true) }
    function stop(): void { root.stop() }
    function togglePause(): void { root.togglePause() }
    function pause(): void { if (root.mode === "recording") root.togglePause() }
    function resume(): void { if (root.mode === "paused") root.togglePause() }
    function discard(): void { root.discard() }
    function cancel(): void { root.cancelCountdown() }
    function open(): void { root.shellPanel("summon") }
    function close(): void { root.shellPanel("hide") }
    function toggle(): void { root.shellPanel("toggle") }
    function refresh(): void { root.refresh() }
    function state(): string { return root.stateIpc() }
  }

  Timer {
    id: messageTimer
    interval: 6000
    onTriggered: root.notice("", false)
  }

  // The pid file Omarchy writes on start and removes on stop.
  Timer {
    interval: 2000
    running: true
    repeat: true
    onTriggered: root.pidTick()
  }

  // While a recording runs: its size, rate and end. Closer while a panel
  // shows them or a stop is under way.
  Timer {
    id: statusTimer
    interval: root.stopping ? 1000 : (root.openPanels > 0 ? 2000 : 5000)
    running: root.status.recording || root.stopping
    repeat: true
    onTriggered: root.refresh()
  }

  // The bar clock and the countdown.
  Timer {
    interval: 1000
    running: root.mode === "recording" || root.mode === "countdown"
    repeat: true
    onTriggered: root.clockTick()
  }

  Process {
    id: statusProc
    command: [root.ctlPath, "status"]
    stdout: StdioCollector { id: statusOut; waitForEnd: true }
    property int lastCode: -1
    onExited: function(exitCode, _exitStatus) { statusProc.lastCode = exitCode }
    onRunningChanged: if (!running) Qt.callLater(function() {
      root.applyStatus(Model.parseStatus(statusProc.lastCode === 0 ? statusOut.text : ""))
      if (root.refreshAgain) root.refresh()
    })
  }

  Process {
    id: webcamProc
    command: ["omarchy-hw-webcam"]
    onExited: function(exitCode, _exitStatus) { root.hasWebcam = exitCode === 0 }
  }

  Command { id: ctl; timeout: 30000 }
  Command { id: setup }

  FileView {
    id: pidFile
    path: root.pidPath
    printErrors: false
    preload: false
    blockAllReads: true
  }

  FileView {
    id: startingFile
    path: root.startingPath
    printErrors: false
    preload: false
    blockAllReads: true
  }

  FileView {
    id: stateFile
    path: root.statePath
    printErrors: false
    blockLoading: true
    atomicWrites: true
  }

  // One argv command at a time; begin() while it runs queues the next one.
  // done(exitCode, stdout) runs once it has ended: -1 when it could not start
  // or the queue is full, -2 when it ran past `timeout` and was killed.
  component Command: Process {
    id: cmd
    property var done: null
    property int lastCode: -1
    property bool timedOut: false
    property int timeout: 10000
    property var queue: []
    property Timer limit: Timer {
      interval: cmd.timeout
      onTriggered: {
        cmd.timedOut = true
        if (cmd.running) cmd.signal(9)
        else Qt.callLater(cmd.finish)
      }
    }
    stdout: StdioCollector { id: output; waitForEnd: true }
    onExited: function(exitCode, _exitStatus) { cmd.lastCode = exitCode }
    onRunningChanged: if (!running) { cmd.limit.stop(); Qt.callLater(cmd.finish) }

    function begin(argv, callback) {
      if (cmd.running || cmd.done !== null) {
        if (cmd.queue.length >= 16) { Qt.callLater(function() { callback(-1, "") }); return false }
        cmd.queue.push({ argv: argv, callback: callback })
        return true
      }
      cmd.lastCode = -1
      cmd.timedOut = false
      cmd.command = argv
      cmd.done = callback
      cmd.limit.restart()
      cmd.running = true
      return true
    }

    function finish() {
      if (cmd.running || cmd.done === null) return
      var callback = cmd.done
      var code = cmd.timedOut ? -2 : cmd.lastCode
      var text = cmd.timedOut ? "" : output.text
      cmd.done = null
      try {
        callback(code, text)
      } finally {
        cmd.next()
      }
    }

    function next() {
      if (cmd.running || cmd.done !== null || cmd.queue.length === 0) return
      var job = cmd.queue.shift()
      cmd.begin(job.argv, job.callback)
    }
  }
}
