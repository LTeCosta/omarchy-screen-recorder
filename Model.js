.pragma library
// Pure state and formatting for the Screen Recorder plugin: no QML, no I/O,
// so tests/model.test.js covers it under Node.

var COUNTDOWNS = [0, 3, 5, 10]
var MAX_TEXT = 4096
var RECORDING_FILE = /^screenrecording-.*\.mp4$/

function text(value) {
  return typeof value === "string" && value.length <= MAX_TEXT && value.indexOf("\0") < 0 ? value : ""
}

function count(value) {
  var number = Number(value)
  return typeof value === "number" && isFinite(number) && number >= 0 ? number : 0
}

function flag(value) {
  return value === true
}

function idleStatus() {
  return {
    ok: false,
    recording: false,
    pid: 0,
    backend: "",
    startTicks: 0,
    elapsed: 0,
    file: "",
    bytes: 0,
    outputDir: "",
    freeBytes: 0,
    desktopAudio: false,
    microphone: false,
    webcam: false,
    canPause: false,
    last: "",
    lastBytes: 0,
    // A gpu-screen-recorder or wf-recorder of the user's that is not an
    // Omarchy recording, and an Omarchy start in its picker or waiting on its
    // recorder: Omarchy's start toggle would stop or cancel either.
    otherRecorder: false,
    starting: false
  }
}

// The JSON `screen-recorder-ctl status` prints, bounded and typed. Anything
// malformed reads as "not recording", never as a half-filled recording.
function parseStatus(raw) {
  var data
  try {
    data = JSON.parse(String(raw || ""))
  } catch (error) {
    return idleStatus()
  }
  if (!data || typeof data !== "object" || Array.isArray(data)) return idleStatus()

  var status = idleStatus()
  status.ok = true
  status.outputDir = text(data.outputDir)
  status.freeBytes = count(data.freeBytes)
  status.last = text(data.last)
  status.lastBytes = count(data.lastBytes)
  status.otherRecorder = flag(data.otherRecorder)
  status.starting = flag(data.starting)

  var pid = count(data.pid)
  var backend = data.backend === "gpu-screen-recorder" || data.backend === "wf-recorder" ? data.backend : ""
  if (data.recording !== true || pid < 1 || pid !== Math.floor(pid) || backend === "") return status

  status.recording = true
  status.pid = pid
  status.backend = backend
  status.startTicks = Math.floor(count(data.startTicks))
  status.elapsed = count(data.elapsed)
  status.file = text(data.file)
  status.bytes = count(data.bytes)
  status.desktopAudio = flag(data.desktopAudio)
  status.microphone = flag(data.microphone)
  status.webcam = flag(data.webcam)
  // Only gpu-screen-recorder pauses (SIGUSR2); wf-recorder has no pause.
  status.canPause = backend === "gpu-screen-recorder"
  return status
}

// Identifies one recording: a pid alone can be reused by a later process.
function recordingKey(status) {
  return status && status.recording ? status.pid + ":" + status.startTicks : ""
}

function emptyPause(key) {
  return { key: key || "", paused: false, pausedSince: 0, pausedMs: 0 }
}

function pausedAt(pause, now) {
  var base = emptyPause(pause.key)
  base.paused = true
  base.pausedSince = now
  base.pausedMs = pause.pausedMs
  return base
}

function resumedAt(pause, now) {
  var base = emptyPause(pause.key)
  base.pausedMs = pause.pausedMs + (pause.paused ? Math.max(0, now - pause.pausedSince) : 0)
  return base
}

// Recorded time in milliseconds: wall time since the recorder started, less
// the time spent paused, which the recording itself does not contain.
function lengthMs(startedAt, now, pause) {
  if (!(startedAt > 0)) return 0
  var paused = pause ? pause.pausedMs + (pause.paused ? Math.max(0, now - pause.pausedSince) : 0) : 0
  return Math.max(0, now - startedAt - paused)
}

function pad(number) {
  return number < 10 ? "0" + number : String(number)
}

// "4:07" under an hour, "1:04:07" from an hour on.
function clock(ms) {
  var seconds = Math.max(0, Math.floor(count(ms) / 1000))
  var hours = Math.floor(seconds / 3600)
  var minutes = Math.floor(seconds % 3600 / 60)
  var rest = seconds % 60
  return hours > 0 ? hours + ":" + pad(minutes) + ":" + pad(rest) : minutes + ":" + pad(rest)
}

// Decimal units, as Omarchy's own "recording saved" notice uses.
function sizeParts(bytes) {
  var units = ["B", "KB", "MB", "GB", "TB"]
  var value = count(bytes)
  var index = 0
  while (value >= 1000 && index < units.length - 1) {
    value /= 1000
    index++
  }
  return { value: value, decimals: index === 0 ? 0 : (value < 10 ? 1 : 0), unit: units[index] }
}

// Bytes per minute of recorded time, once there is enough of it to mean much.
function bytesPerMinute(bytes, recordedMs) {
  if (!(recordedMs >= 5000) || !(bytes > 0)) return 0
  return bytes / (recordedMs / 60000)
}

function fileName(path) {
  var value = text(path)
  var slash = value.lastIndexOf("/")
  return slash >= 0 ? value.slice(slash + 1) : value
}

function isOmarchyRecording(path) {
  return RECORDING_FILE.test(fileName(path))
}

// The recorder's start in milliseconds since the epoch, from a status read at
// `receivedAt` that says it has run `elapsed` seconds.
function startedAt(receivedAt, elapsed) {
  return receivedAt > 0 ? receivedAt - count(elapsed) * 1000 : 0
}

// The pause bookkeeping that belongs to the recording `key`: what is kept
// when it is the same recording, a fresh record otherwise.
function pauseFor(pause, key) {
  if (!pause || pause.key !== key) return emptyPause(key)
  // No recording: only an empty record is kept as it is, so an idle status
  // read neither changes nor rewrites anything.
  return key !== "" || (!pause.paused && pause.pausedMs === 0) ? pause : emptyPause(key)
}

// Whether Omarchy's pid file names a recorder now that it did not name when a
// start was asked for: a recording began since. A file that went away or
// still holds the same pid is not one.
function pidFileChanged(before, now) {
  var current = String(now || "").trim()
  return current !== "" && current !== String(before || "").trim()
}

// What a `screen-recorder-ctl pause` exit code means.
function pauseOutcome(exitCode) {
  if (exitCode === 0) return "toggled"
  if (exitCode === 3) return "cannotPause"
  if (exitCode === 1) return "gone"
  return "failed"
}

// What a `screen-recorder-ctl discard` exit code means. Only "discarded" and
// "trashFailed" end the recording; after any other the recorder runs on as it
// was, paused or not.
function discardOutcome(exitCode) {
  if (exitCode === 0) return "discarded"
  if (exitCode === 4) return "trashFailed"
  if (exitCode === 1) return "gone"
  if (exitCode === 5) return "refused"
  if (exitCode === 6) return "omarchyBusy"
  return "failed"
}

// The service's notices: message key and its English text, used when the
// catalog lacks the key.
var MESSAGES = {
  "service.alreadyRecording": "A recording is already running",
  "service.cannotPause": "wf-recorder cannot pause a recording",
  "service.recordingGone": "The recording has already ended",
  "service.trashFailed": "The recording ended, but it could not be moved to the Trash",
  "service.actionFailed": "The recorder did not respond",
  "service.discarded": "Recording discarded; moved to the Trash",
  "service.discardRefused": "Not discarded: the recording's file is not one Omarchy named",
  "service.omarchyBusy": "Omarchy is busy starting or stopping a recording; try again",
  "service.statusFailed": "Could not read the recording status; try again",
  "service.startDropped": "The recording did not start because another action was still running",
  "service.otherRecorder": "Another screen recorder is running; starting would stop it",
  "service.omarchyStarting": "Omarchy is already starting a recording",
  "service.webcamTimeout": "The webcam did not answer; recording without it"
}

function messageFallback(key) {
  return Object.prototype.hasOwnProperty.call(MESSAGES, key) ? MESSAGES[key] : ""
}

// The notice for a failed pause or discard outcome.
function outcomeMessage(outcome) {
  var keys = {
    cannotPause: "service.cannotPause",
    gone: "service.recordingGone",
    trashFailed: "service.trashFailed",
    refused: "service.discardRefused",
    omarchyBusy: "service.omarchyBusy"
  }
  return Object.prototype.hasOwnProperty.call(keys, outcome) ? keys[outcome] : "service.actionFailed"
}

// `template` with %1, %2, ... replaced by `args`, in one pass, so an argument
// that itself holds "%2" is left as it is.
function fillMessage(template, args) {
  var list = Array.isArray(args) ? args : []
  return String(template || "").replace(/%([1-9])/g, function(match, digit) {
    var index = Number(digit) - 1
    return index < list.length ? String(list[index]) : match
  })
}

// Why a start must not run Omarchy's start toggle now, as a message key, or
// "" when it may: the toggle would stop a running recording, cancel a start in
// its picker, or, with no pid file, stop any other recorder the user runs.
function startRefusal(status) {
  if (!status || status.ok !== true) return "service.statusFailed"
  if (status.recording) return "service.alreadyRecording"
  if (status.starting) return "service.omarchyStarting"
  if (status.otherRecorder) return "service.otherRecorder"
  return ""
}

// What a start launches with: the webcam only while one is present, so an
// option saved before the camera went away does not make every start fail.
function launchOptions(options, hasWebcam) {
  var opts = normalizeOptions(options)
  opts.webcam = opts.webcam && hasWebcam === true
  return opts
}

function webcamStep(step) {
  return step === "smaller" || step === "larger" ? step : ""
}

// ${XDG_STATE_HOME:-$HOME/.local/state}/omarchy/<id>; a relative
// XDG_STATE_HOME is ignored, as the XDG spec says.
function stateDirectory(xdgStateHome, home, id) {
  var xdg = typeof xdgStateHome === "string" ? xdgStateHome : ""
  var base = xdg.charAt(0) === "/" ? xdg : String(home || "") + "/.local/state"
  return base.replace(/\/+$/, "") + "/omarchy/" + id
}

// Open panels, one entry per live widget: { instanceKey: opened }.
function withPanel(panels, key, opened) {
  var next = {}
  for (var name in panels) next[name] = panels[name]
  next[String(key)] = opened === true
  return next
}

function withoutPanel(panels, key) {
  var next = {}
  for (var name in panels) if (name !== String(key)) next[name] = panels[name]
  return next
}

function openPanelCount(panels) {
  var total = 0
  for (var name in panels) if (panels[name] === true) total++
  return total
}

function defaultOptions() {
  return { desktopAudio: true, microphone: false, webcam: false, countdown: 0 }
}

function normalizeOptions(value) {
  var options = defaultOptions()
  if (!value || typeof value !== "object") return options
  if (typeof value.desktopAudio === "boolean") options.desktopAudio = value.desktopAudio
  if (typeof value.microphone === "boolean") options.microphone = value.microphone
  if (typeof value.webcam === "boolean") options.webcam = value.webcam
  if (COUNTDOWNS.indexOf(value.countdown) >= 0) options.countdown = value.countdown
  return options
}

function normalizePause(value) {
  if (!value || typeof value !== "object" || typeof value.key !== "string" || !/^[0-9]+:[0-9]+$/.test(value.key))
    return emptyPause("")
  var pause = emptyPause(value.key)
  pause.paused = value.paused === true
  pause.pausedSince = pause.paused ? count(value.pausedSince) : 0
  pause.pausedMs = count(value.pausedMs)
  return pause
}

// The plugin's state file: the start options last chosen and the pause
// bookkeeping of the running recording, so a shell reload keeps both.
function parseState(raw) {
  var data = null
  try {
    data = JSON.parse(String(raw || ""))
  } catch (error) {
    data = null
  }
  if (!data || typeof data !== "object") data = {}
  return { options: normalizeOptions(data.options), pause: normalizePause(data.pause) }
}

function serializeState(options, pause) {
  return JSON.stringify({ options: normalizeOptions(options), pause: normalizePause(pause) }, null, 2) + "\n"
}

function nextCountdown(current) {
  var index = COUNTDOWNS.indexOf(current)
  return COUNTDOWNS[(index + 1) % COUNTDOWNS.length]
}

// The argv that starts a recording through Omarchy's own command, which owns
// the region picker, the recorder, finalizing and the "saved" notice.
function startCommand(options, fullscreen) {
  var opts = normalizeOptions(options)
  var argv = ["omarchy-capture-screenrecording"]
  if (fullscreen) argv.push("--fullscreen")
  if (opts.desktopAudio) argv.push("--with-desktop-audio")
  if (opts.microphone) argv.push("--with-microphone-audio")
  if (opts.webcam) argv.push("--with-webcam")
  return argv
}

// What the bar shows: idle, a countdown before starting, or a live recording,
// running or paused.
function mode(status, pause, countdownLeft) {
  if (countdownLeft > 0) return "countdown"
  if (!status || !status.recording) return "idle"
  return pause && pause.paused && pause.key === recordingKey(status) ? "paused" : "recording"
}

function stateReport(status, pause, countdownLeft, recordedMs, options) {
  var current = mode(status, pause, countdownLeft)
  return {
    mode: current,
    recording: !!(status && status.recording),
    paused: current === "paused",
    countdown: countdownLeft > 0 ? countdownLeft : 0,
    seconds: Math.floor(count(recordedMs) / 1000),
    file: status && status.recording ? status.file : "",
    bytes: status && status.recording ? status.bytes : 0,
    backend: status && status.recording ? status.backend : "",
    options: normalizeOptions(options)
  }
}
