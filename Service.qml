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
  // The last notice, as a catalog key and its %1.. arguments; `message` is
  // its text in the current language, cleared after 6 s.
  property string messageKey: ""
  property var messageArgs: []
  property bool messageIsError: false
  readonly property string message: messageKey !== ""
    ? Model.fillMessage(strings.t(messageKey, Model.messageFallback(messageKey)), messageArgs) : ""
  // The microphone the recording takes in: the source linked into the
  // recorder's own capture stream, as Omarchy's recording indicator finds it,
  // which need not be the default input any more. Without one (no recording,
  // or no microphone in it yet), the default input.
  readonly property var captureStreams: {
    if (!status.recording || !status.microphone || !Pipewire.nodes) return []
    var nodes = Pipewire.nodes.values
    var streams = []
    for (var i = 0; i < nodes.length; i++)
      if (nodes[i] && nodes[i].isStream && !nodes[i].isSink) streams.push(nodes[i])
    return streams
  }
  readonly property var recordedMicrophone: {
    if (captureStreams.length === 0 || !Pipewire.linkGroups) return null
    var groups = Pipewire.linkGroups.values
    for (var i = 0; i < groups.length; i++) {
      var source = groups[i].source
      var stream = groups[i].target
      if (!source || !stream || !isRecorderStream(stream)) continue
      if (source.isSink || source.isStream || !source.audio) continue
      return source
    }
    return null
  }
  readonly property var micSource: recordedMicrophone ? recordedMicrophone : Pipewire.defaultAudioSource
  readonly property bool microphoneAvailable: micSource !== null
  // A virtual default source has no PwNode.audio in Quickshell; its mute goes
  // through wpctl (UntypedInput), as the shell's own microphone widget does.
  readonly property bool micViaWpctl: !recordedMicrophone && UntypedInput.active
  readonly property bool microphoneMuted: micViaWpctl ? (!UntypedInput.known || UntypedInput.muted)
    : (micSource && micSource.audio ? micSource.audio.muted : true)
  property bool hasWebcam: false
  // A status read or webcam check is running.
  readonly property bool reading: statusProc.running
  readonly property bool webcamChecking: webcamProc.running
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
  // The recording a stop was sent for ("" during a start).
  property string stoppingKey: ""
  property bool acting: false
  // A discard is running: it may copy the whole recording into the home
  // trash, which takes minutes for a long one on a slow disk.
  property bool discarding: false
  // Whether this is the plugin's live service: the one registered in
  // ServiceLink, the newest built. A reloaded plugin can build its new
  // service before the old one is gone; only the live one answers IPC, runs
  // commands, counts down or writes the state file.
  property bool live: false
  property var linkListener: null
  // Omarchy's pid file as it read when the start was asked for, so a launch
  // can tell that a recording began since.
  property string startPidText: ""
  property bool pendingFullscreen: false
  // A start waiting for its checks: { fullscreen, status, webcamDone }, with
  // status null until a fresh read arrives.
  property var pendingLaunch: null
  // A webcam check asked for while one ran: run another once it ends.
  property bool webcamAgain: false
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
  // A status read that runs longer is killed and counts as failed; a start
  // whose checks have not answered by launchCheckMs is dropped.
  readonly property int statusTimeoutMs: 5000
  readonly property int webcamTimeoutMs: 3000
  readonly property int discardTimeoutMs: 1800000
  readonly property int launchCheckMs: 6000

  Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  function refresh() {
    if (statusProc.running) {
      refreshAgain = true
      return
    }
    refreshAgain = false
    statusProc.lastCode = -1
    statusProc.timedOut = false
    statusProc.startedAt = Date.now()
    statusProc.running = true
    statusLimit.restart()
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

  function isRecorderStream(node) {
    var binary = node && node.properties ? node.properties["application.process.binary"] : ""
    return binary === "gpu-screen-recorder" || binary === "wf-recorder"
  }

  // Only a running recording refuses at once: it is polled while it runs, so
  // the status in hand is fresh about it. Whether another recorder runs or an
  // Omarchy start is under way is read only now and then, so launch()'s fresh
  // read decides those.
  function start(fullscreen) {
    if (!live) return false
    if (status.ok && status.recording) {
      notice("service.alreadyRecording", [], true)
      return false
    }
    // omarchy-capture-screenrecording toggles: a second start while the
    // first is in its picker would cancel it.
    if (busy || countdownLeft > 0) return false
    startPidText = readPidFile()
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

  // omarchy-capture-screenrecording toggles, and the status in hand may be up
  // to a poll old: a recording a keybinding started since would be stopped, a
  // start in its picker cancelled, and with no pid file any other recorder of
  // the user's stopped. So a start first reads the status afresh, and checks
  // the webcam again when it would take one, and launches only if the status
  // is readable and none of those holds. Both checks must begin after the
  // request; a start whose checks do not answer in time is dropped.
  function launch(fullscreen) {
    launching = true
    launchedAt = Date.now()
    pendingLaunch = { fullscreen: fullscreen === true, status: null, webcamDone: !options.webcam, webcamTimedOut: false }
    launchCheck.restart()
    refresh()
    if (options.webcam) checkWebcam(true)
  }

  function tryLaunch() {
    var request = pendingLaunch
    if (request === null || request.status === null || !request.webcamDone) return
    pendingLaunch = null
    launchCheck.stop()
    finishLaunch(request, request.status)
  }

  function dropLaunch(key) {
    pendingLaunch = null
    launchCheck.stop()
    launching = false
    if (key) notice(key, [], true)
  }

  function finishLaunch(request, next) {
    if (!live) {
      dropLaunch("")
      return
    }
    var refusal = Model.startRefusal(next)
    // The read can miss a recording that began a moment ago (Omarchy rewrites
    // its pid file); a pid file written since the request is one.
    if (refusal === "" && Model.pidFileChanged(startPidText, readPidFile())) refusal = "service.alreadyRecording"
    if (refusal !== "") {
      dropLaunch(refusal)
      return
    }
    launchedAt = Date.now()
    Quickshell.execDetached(Model.startCommand(Model.launchOptions(options, hasWebcam), request.fullscreen))
    if (request.webcamTimedOut) notice("service.webcamTimeout", [], true)
  }

  // Omarchy's own stop finalizes the file and shows the "saved" notice; sent
  // during a start, it cancels that start.
  function stop() {
    if (countdownLeft > 0) return cancelCountdown()
    // A start still waiting for its checks has launched nothing yet.
    if (pendingLaunch !== null) {
      dropLaunch("")
      return true
    }
    if (!live) return false
    if (!status.recording && !launching) return false
    if (stopping || acting) return false
    stopping = true
    stoppedAt = Date.now()
    stoppingKey = recordingKey
    Quickshell.execDetached(["omarchy-capture-screenrecording", "--stop-recording"])
    return true
  }

  function togglePause() {
    if (!live || !status.recording || busy) return false
    if (!status.canPause) {
      notice("service.cannotPause", [], true)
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
    if (!live || !status.recording || busy) return false
    acting = true
    discarding = true
    discardCmd.begin([ctlPath, "discard", String(status.pid), String(status.startTicks)], function(code, _out) {
      root.acting = false
      root.discarding = false
      var outcome = Model.discardOutcome(code)
      // The pause bookkeeping follows the next status read: it is dropped
      // once the recording is gone, and kept when a refused or failed discard
      // left it running, paused or not.
      if (outcome === "discarded") {
        Quickshell.execDetached(["omarchy-notification-send", strings.t("service.discarded", Model.messageFallback("service.discarded"))])
        root.notice("service.discarded", [], false)
        root.refresh()
      } else {
        root.actionFailed(outcome)
      }
    })
    return true
  }

  function actionFailed(outcome) {
    notice(Model.outcomeMessage(outcome), [], true)
    if (outcome !== "cannotPause") refresh()
  }

  function setOption(name, value) {
    if (!live) return false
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

  // `fresh`: the answer must come from a check that began now.
  function checkWebcam(fresh) {
    if (webcamProc.running) {
      if (fresh === true) webcamAgain = true
      return
    }
    webcamAgain = false
    webcamProc.lastCode = -1
    webcamProc.timedOut = false
    webcamProc.running = true
    webcamLimit.restart()
  }

  // Runs a turn after the check ended; one started since answers instead. A
  // check that hung counts as no webcam, and a start goes on without it.
  function webcamChecked(exitCode, timedOut) {
    if (webcamProc.running) return
    hasWebcam = exitCode === 0 && !timedOut
    if (webcamAgain) {
      checkWebcam(false)
      return
    }
    if (pendingLaunch !== null) {
      pendingLaunch.webcamDone = true
      pendingLaunch.webcamTimedOut = timedOut === true
      tryLaunch()
    }
  }

  function notice(key, args, isError) {
    messageKey = String(key || "")
    messageArgs = Array.isArray(args) ? args : []
    messageIsError = isError === true && messageKey !== ""
    if (messageKey !== "") messageTimer.restart()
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
    if (next.recording) {
      launching = false
      // A recording other than the one stopped: the stop lost a race with a
      // start, which went on to record.
      if (stopping && key !== stoppingKey) stopping = false
    } else {
      stopping = false
    }
    updateClock()
  }

  // A start waits for a read that began after it was asked for: the last one
  // of a run, since a refresh during a read queues another.
  // Runs a turn after the read ended; a read started since then delivers
  // its own answer, so this one stands down.
  function statusRead(code, timedOut, text, startedAt) {
    if (statusProc.running) return
    var next = Model.parseStatus(code === 0 && !timedOut ? text : "")
    applyStatus(next)
    if (refreshAgain) {
      refresh()
      return
    }
    // A launched start ends without a recording (a cancelled picker, a start
    // that failed) once a read begun past the grace shows no Omarchy start
    // under way. ctl's `starting` discounts a marker its start left behind.
    if (launching && pendingLaunch === null && next.ok && !next.starting && startedAt - launchedAt > launchGraceMs)
      launching = false
    if (pendingLaunch !== null && pendingLaunch.status === null) {
      pendingLaunch.status = next
      tryLaunch()
    }
  }

  // A newer service took over: this one stops counting down and drops a
  // start it has not launched.
  function linkChanged(next) {
    live = next === root
    if (live) return
    countdownLeft = 0
    if (pendingLaunch !== null) dropLaunch("")
  }

  function readPidFile() {
    pidFile.reload()
    return pidFile.text()
  }

  function pidTick() {
    pidFile.reload()
    var text = pidFile.text()
    if (text !== lastPidText) {
      lastPidText = text
      refresh()
    }
    var now = Date.now()
    if (launching && now - launchedAt > launchLimitMs) dropLaunch("")
    if (stopping && now - stoppedAt > stopLimitMs) stopping = false
  }

  function clockTick() {
    if (countdownLeft > 0 && !live) countdownLeft = 0
    if (countdownLeft > 0) {
      countdownLeft--
      if (countdownLeft === 0) {
        if (status.ok && status.recording) notice("service.alreadyRecording", [], true)
        else if (busy) notice("service.startDropped", [], true)
        else launch(pendingFullscreen)
      }
    }
    updateClock()
  }

  function saveState() {
    // A superseded service would write back what it last held over what the
    // live one, or an edit, put there.
    if (!live) return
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
    linkListener = function(next) { root.linkChanged(next) }
    ServiceLink.subscribe(linkListener)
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
  Component.onDestruction: {
    live = false
    ServiceLink.unsubscribe(linkListener)
    ServiceLink.unregister(root)
  }

  onOpenPanelsChanged: statusTimer.restart()

  // Tracked, because a node's properties, which name the program behind it,
  // stay empty until it is bound.
  PwObjectTracker { objects: root.captureStreams }
  PwObjectTracker { objects: root.micSource ? [root.micSource] : [] }

  Timer {
    interval: 150
    running: true
    onTriggered: root.ipcReady = true
  }

  ShellIpc {
    enabled: root.ipcReady && root.live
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
    onTriggered: root.notice("", [], false)
  }

  // The pid file Omarchy writes on start and removes on stop.
  Timer {
    interval: 2000
    running: true
    repeat: true
    onTriggered: root.pidTick()
  }

  // While a recording runs: its size, rate and end. Closer while a panel
  // shows them or a stop is under way. While a launched start has not yet
  // shown a recording: whether Omarchy's start is still under way.
  Timer {
    id: statusTimer
    interval: root.stopping ? 1000 : (root.openPanels > 0 || root.launching ? 2000 : 5000)
    running: root.status.recording || root.stopping || (root.launching && root.pendingLaunch === null)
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
    property bool timedOut: false
    property real startedAt: 0
    onExited: function(exitCode, _exitStatus) { statusProc.lastCode = exitCode }
    onRunningChanged: if (!running) {
      statusLimit.stop()
      Qt.callLater(function() { root.statusRead(statusProc.lastCode, statusProc.timedOut, statusOut.text, statusProc.startedAt) })
    }
  }

  // A status read that hangs (df or find on a stalled network directory).
  Timer {
    id: statusLimit
    interval: root.statusTimeoutMs
    onTriggered: if (statusProc.running) {
      statusProc.timedOut = true
      statusProc.signal(9)
    }
  }

  Timer {
    id: launchCheck
    interval: root.launchCheckMs
    onTriggered: if (root.pendingLaunch !== null) root.dropLaunch("service.statusFailed")
  }

  Process {
    id: webcamProc
    command: ["omarchy-hw-webcam"]
    property int lastCode: -1
    property bool timedOut: false
    onExited: function(exitCode, _exitStatus) { webcamProc.lastCode = exitCode }
    onRunningChanged: if (!running) {
      webcamLimit.stop()
      Qt.callLater(function() { root.webcamChecked(webcamProc.lastCode, webcamProc.timedOut) })
    }
  }

  // omarchy-hw-webcam can fall back to v4l2-ctl, which a wedged camera hangs.
  Timer {
    id: webcamLimit
    interval: root.webcamTimeoutMs
    onTriggered: if (webcamProc.running) {
      webcamProc.timedOut = true
      webcamProc.signal(9)
    }
  }

  Command { id: ctl; timeout: 30000 }
  // Never cut short while it may be copying: a killed discard would leave the
  // recording both in the trash and in place.
  Command { id: discardCmd; timeout: root.discardTimeoutMs }
  Command { id: setup }

  FileView {
    id: pidFile
    path: root.pidPath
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
