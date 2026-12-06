// Tests for the Screen Recorder plugin's Model.js.
// Run from the plugin directory: node --test
"use strict"
const assert = require("node:assert")
const { test } = require("node:test")
const fs = require("fs")
const path = require("path")
const vm = require("vm")

const source = fs.readFileSync(path.join(__dirname, "../Model.js"), "utf8")
const Model = {}
vm.runInNewContext(source.replace(/^\.pragma library$/m, ""), Model)

// vm-context objects have a foreign prototype; compare them as plain JSON.
const plain = value => JSON.parse(JSON.stringify(value))

const recording = {
  recording: true,
  pid: 4242,
  backend: "gpu-screen-recorder",
  startTicks: 987654,
  elapsed: 12.5,
  file: "/home/user/Videos/screenrecording-2026-12-06_10-00-00.mp4",
  bytes: 1500000,
  outputDir: "/home/user/Videos",
  freeBytes: 5e11,
  desktopAudio: true,
  microphone: false,
  webcam: true,
  last: "/home/user/Videos/screenrecording-2026-12-05_09-00-00.mp4",
  lastBytes: 2000000,
  otherRecorder: false,
  starting: false
}
const parse = value => Model.parseStatus(JSON.stringify(value))

test("status of a running recording", () => {
  const status = parse(recording)
  assert.deepStrictEqual(plain(status), { ...recording, ok: true, canPause: true })
  assert.strictEqual(Model.recordingKey(status), "4242:987654")
  const wf = parse({ ...recording, backend: "wf-recorder" })
  assert.deepStrictEqual([wf.recording, wf.canPause], [true, false])
})

test("idle status keeps the output directory and the last recording", () => {
  const status = parse({ recording: false, outputDir: "/v", freeBytes: 10, last: "/v/a.mp4", lastBytes: 3, pid: 9 })
  assert.deepStrictEqual([status.ok, status.recording, status.pid, status.outputDir, status.last, status.lastBytes],
    [true, false, 0, "/v", "/v/a.mp4", 3])
  assert.strictEqual(Model.recordingKey(status), "")
  assert.strictEqual(Model.recordingKey(null), "")
})

test("malformed status reads as not recording, never half filled", () => {
  for (const raw of ["", "{", "null", "[]", "42", "\"text\"", undefined, null]) {
    const status = Model.parseStatus(raw)
    assert.deepStrictEqual(plain(status), plain(Model.idleStatus()), String(raw))
    assert.strictEqual(status.ok, false)
  }
  const cases = [
    { recording: "true" },
    { pid: 0 },
    { pid: -1 },
    { pid: 1.5 },
    { pid: "4242" },
    { pid: Infinity },
    { backend: "ffmpeg" },
    { backend: "" }
  ]
  for (const change of cases) {
    const status = parse({ ...recording, ...change })
    assert.deepStrictEqual([status.ok, status.recording, status.pid, status.file, status.backend, status.canPause],
      [true, false, 0, "", "", false], JSON.stringify(change))
    assert.strictEqual(status.outputDir, "/home/user/Videos")
  }
})

test("status fields are bounded and typed", () => {
  const status = parse({
    ...recording,
    startTicks: 12.7,
    elapsed: -4,
    bytes: "100",
    freeBytes: -1,
    lastBytes: null,
    file: "x".repeat(4097),
    last: "a\u0000b",
    outputDir: 7,
    desktopAudio: "yes",
    microphone: 1,
    webcam: null
  })
  assert.deepStrictEqual(
    [status.recording, status.startTicks, status.elapsed, status.bytes, status.freeBytes, status.lastBytes],
    [true, 12, 0, 0, 0, 0])
  assert.deepStrictEqual([status.file, status.last, status.outputDir], ["", "", ""])
  assert.deepStrictEqual([status.desktopAudio, status.microphone, status.webcam], [false, false, false])
  assert.strictEqual(parse({ ...recording, file: "x".repeat(4096) }).file.length, 4096)
})

test("pause and resume bookkeeping", () => {
  const key = "4242:987654"
  let pause = Model.emptyPause(key)
  assert.deepStrictEqual(plain(pause), { key, paused: false, pausedSince: 0, pausedMs: 0 })
  assert.deepStrictEqual(plain(Model.emptyPause()), { key: "", paused: false, pausedSince: 0, pausedMs: 0 })

  pause = Model.pausedAt(pause, 10000)
  assert.deepStrictEqual(plain(pause), { key, paused: true, pausedSince: 10000, pausedMs: 0 })
  pause = Model.resumedAt(pause, 13000)
  assert.deepStrictEqual(plain(pause), { key, paused: false, pausedSince: 0, pausedMs: 3000 })
  pause = Model.resumedAt(pause, 20000)
  assert.strictEqual(pause.pausedMs, 3000, "resuming a running recording adds nothing")
  pause = Model.pausedAt(pause, 20000)
  pause = Model.resumedAt(pause, 19000)
  assert.strictEqual(pause.pausedMs, 3000, "a clock that went back adds nothing")
  pause = Model.pausedAt(pause, 30000)
  pause = Model.resumedAt(pause, 32500)
  assert.strictEqual(pause.pausedMs, 5500)
})

test("pause bookkeeping follows its recording", () => {
  const pause = Model.pausedAt(Model.emptyPause("1:2"), 100)
  assert.strictEqual(Model.pauseFor(pause, "1:2"), pause)
  assert.deepStrictEqual(plain(Model.pauseFor(pause, "1:3")), plain(Model.emptyPause("1:3")))
  assert.deepStrictEqual(plain(Model.pauseFor(pause, "")), plain(Model.emptyPause("")))
  assert.deepStrictEqual(plain(Model.pauseFor(Model.emptyPause(""), "")), plain(Model.emptyPause("")))
  assert.deepStrictEqual(plain(Model.pauseFor(null, "1:2")), plain(Model.emptyPause("1:2")))
})

test("lengthMs leaves out paused time", () => {
  const start = 1000000
  assert.strictEqual(Model.lengthMs(start, start + 60000, null), 60000)
  assert.strictEqual(Model.lengthMs(start, start + 60000, Model.emptyPause("k")), 60000)
  const resumed = { key: "k", paused: false, pausedSince: 0, pausedMs: 15000 }
  assert.strictEqual(Model.lengthMs(start, start + 60000, resumed), 45000)
  const paused = { key: "k", paused: true, pausedSince: start + 50000, pausedMs: 15000 }
  assert.strictEqual(Model.lengthMs(start, start + 50000, paused), 35000)
  assert.strictEqual(Model.lengthMs(start, start + 70000, paused), 35000, "frozen while paused")
  assert.strictEqual(Model.lengthMs(0, start, null), 0)
  assert.strictEqual(Model.lengthMs(NaN, start, null), 0)
  assert.strictEqual(Model.lengthMs(start, start - 5000, null), 0, "never negative")
})

test("startedAt from a status read", () => {
  assert.strictEqual(Model.startedAt(100000, 12.5), 87500)
  assert.strictEqual(Model.startedAt(100000, -3), 100000)
  assert.strictEqual(Model.startedAt(100000, "12"), 100000)
  assert.strictEqual(Model.startedAt(0, 12), 0)
})

test("clock", () => {
  const cases = [[0, "0:00"], [999, "0:00"], [1000, "0:01"], [59999, "0:59"], [60000, "1:00"], [247000, "4:07"],
    [3599000, "59:59"], [3600000, "1:00:00"], [3847000, "1:04:07"], [36000000, "10:00:00"],
    [-5000, "0:00"], [NaN, "0:00"], ["60000", "0:00"], [undefined, "0:00"]]
  for (const [ms, text] of cases) assert.strictEqual(Model.clock(ms), text, String(ms))
})

test("sizeParts uses decimal units", () => {
  const cases = [
    [0, { value: 0, decimals: 0, unit: "B" }],
    [999, { value: 999, decimals: 0, unit: "B" }],
    [1000, { value: 1, decimals: 1, unit: "KB" }],
    [1500000, { value: 1.5, decimals: 1, unit: "MB" }],
    [12400000, { value: 12.4, decimals: 0, unit: "MB" }],
    [2.5e9, { value: 2.5, decimals: 1, unit: "GB" }],
    [5e15, { value: 5000, decimals: 0, unit: "TB" }],
    [-1, { value: 0, decimals: 0, unit: "B" }],
    ["1000", { value: 0, decimals: 0, unit: "B" }]
  ]
  for (const [bytes, parts] of cases) assert.deepStrictEqual(plain(Model.sizeParts(bytes)), parts, String(bytes))
})

test("bytesPerMinute needs five seconds of recording", () => {
  assert.strictEqual(Model.bytesPerMinute(1000000, 4999), 0)
  assert.strictEqual(Model.bytesPerMinute(1000000, 5000), 12000000)
  assert.strictEqual(Model.bytesPerMinute(30000000, 120000), 15000000)
  assert.strictEqual(Model.bytesPerMinute(0, 60000), 0)
  assert.strictEqual(Model.bytesPerMinute(-5, 60000), 0)
  assert.strictEqual(Model.bytesPerMinute(1000, NaN), 0)
})

test("file names", () => {
  assert.strictEqual(Model.fileName("/a/b/screenrecording-1.mp4"), "screenrecording-1.mp4")
  assert.strictEqual(Model.fileName("plain.mp4"), "plain.mp4")
  assert.strictEqual(Model.fileName(42), "")
  assert.strictEqual(Model.isOmarchyRecording("/v/screenrecording-2026-12-06_10-00-00.mp4"), true)
  assert.strictEqual(Model.isOmarchyRecording("/v/other.mp4"), false)
  assert.strictEqual(Model.isOmarchyRecording("/v/screenrecording-1.mkv"), false)
})

test("options are normalized", () => {
  assert.deepStrictEqual(plain(Model.defaultOptions()), { desktopAudio: true, microphone: false, webcam: false, countdown: 0 })
  assert.deepStrictEqual(plain(Model.normalizeOptions(null)), plain(Model.defaultOptions()))
  assert.deepStrictEqual(plain(Model.normalizeOptions({ desktopAudio: false, microphone: true, webcam: true, countdown: 5 })),
    { desktopAudio: false, microphone: true, webcam: true, countdown: 5 })
  assert.deepStrictEqual(plain(Model.normalizeOptions({ desktopAudio: "no", microphone: 1, countdown: 4 })),
    plain(Model.defaultOptions()))
  assert.strictEqual(Model.normalizeOptions({ countdown: "3" }).countdown, 0)
  for (const value of [0, 3, 5, 10]) assert.strictEqual(Model.normalizeOptions({ countdown: value }).countdown, value)
})

test("countdown cycles Off, 3, 5, 10", () => {
  assert.deepStrictEqual([0, 3, 5, 10, 7].map(Model.nextCountdown), [3, 5, 10, 0, 0])
})

test("state file round trip", () => {
  const options = { desktopAudio: false, microphone: true, webcam: true, countdown: 10 }
  const pause = { key: "4242:987654", paused: true, pausedSince: 1234, pausedMs: 5678 }
  const text = Model.serializeState(options, pause)
  assert.ok(text.endsWith("\n"))
  const state = Model.parseState(text)
  assert.deepStrictEqual(plain(state), { options, pause })
  assert.strictEqual(Model.serializeState(state.options, state.pause), text)

  const running = Model.parseState(Model.serializeState(options, { ...pause, paused: false, pausedSince: 99 }))
  assert.deepStrictEqual(plain(running.pause), { key: pause.key, paused: false, pausedSince: 0, pausedMs: 5678 })
})

test("state file damage falls back to defaults", () => {
  const empty = { options: plain(Model.defaultOptions()), pause: plain(Model.emptyPause("")) }
  for (const raw of ["", "{", "null", "[]", "7", undefined]) assert.deepStrictEqual(plain(Model.parseState(raw)), empty, String(raw))
  for (const key of ["", "4242", "a:b", "1:2:3", 12, null]) {
    const state = Model.parseState(JSON.stringify({ pause: { key, paused: true, pausedSince: 1, pausedMs: 2 } }))
    assert.deepStrictEqual(plain(state.pause), plain(Model.emptyPause("")), String(key))
  }
  const odd = Model.parseState(JSON.stringify({ options: { countdown: 7, webcam: "yes" }, pause: { key: "1:2", paused: "yes", pausedMs: -4 } }))
  assert.deepStrictEqual(plain(odd), { options: plain(Model.defaultOptions()), pause: { key: "1:2", paused: false, pausedSince: 0, pausedMs: 0 } })
})

test("startCommand calls Omarchy's own recorder", () => {
  assert.deepStrictEqual(plain(Model.startCommand(null, false)), ["omarchy-capture-screenrecording", "--with-desktop-audio"])
  assert.deepStrictEqual(plain(Model.startCommand({ desktopAudio: false }, false)), ["omarchy-capture-screenrecording"])
  assert.deepStrictEqual(plain(Model.startCommand({ desktopAudio: true, microphone: true, webcam: true, countdown: 3 }, true)),
    ["omarchy-capture-screenrecording", "--fullscreen", "--with-desktop-audio", "--with-microphone-audio", "--with-webcam"])
  assert.deepStrictEqual(plain(Model.startCommand({ desktopAudio: false, microphone: "yes", webcam: 1 }, 1)),
    ["omarchy-capture-screenrecording", "--fullscreen"])
})

test("mode", () => {
  const status = parse(recording)
  const key = Model.recordingKey(status)
  assert.strictEqual(Model.mode(Model.idleStatus(), null, 0), "idle")
  assert.strictEqual(Model.mode(null, null, 0), "idle")
  assert.strictEqual(Model.mode(Model.idleStatus(), null, 3), "countdown")
  assert.strictEqual(Model.mode(status, null, 0), "recording")
  assert.strictEqual(Model.mode(status, Model.emptyPause(key), 0), "recording")
  assert.strictEqual(Model.mode(status, Model.pausedAt(Model.emptyPause(key), 1), 0), "paused")
  assert.strictEqual(Model.mode(status, Model.pausedAt(Model.emptyPause("1:2"), 1), 0), "recording",
    "a pause of another recording does not count")
})

test("stateReport", () => {
  const status = parse(recording)
  const key = Model.recordingKey(status)
  const options = { desktopAudio: true, microphone: true, webcam: false, countdown: 3 }
  assert.deepStrictEqual(plain(Model.stateReport(status, Model.pausedAt(Model.emptyPause(key), 1), 0, 65999, options)), {
    mode: "paused", recording: true, paused: true, countdown: 0, seconds: 65,
    file: recording.file, bytes: recording.bytes, backend: "gpu-screen-recorder", options
  })
  assert.deepStrictEqual(plain(Model.stateReport(Model.idleStatus(), null, 3, 0, null)), {
    mode: "countdown", recording: false, paused: false, countdown: 3, seconds: 0,
    file: "", bytes: 0, backend: "", options: plain(Model.defaultOptions())
  })
  assert.strictEqual(Model.stateReport(null, null, -1, NaN, null).mode, "idle")
  assert.strictEqual(Model.stateReport(null, null, -1, NaN, null).countdown, 0)
})

test("action outcomes", () => {
  assert.deepStrictEqual([0, 3, 1, 2, -1, -2].map(Model.pauseOutcome), ["toggled", "cannotPause", "gone", "failed", "failed", "failed"])
  assert.deepStrictEqual([0, 4, 1, 5, 6, 2, 3, -1, -2].map(Model.discardOutcome),
    ["discarded", "trashFailed", "gone", "refused", "omarchyBusy", "failed", "failed", "failed", "failed"])
  assert.deepStrictEqual(["smaller", "larger", "huge", null].map(Model.webcamStep), ["smaller", "larger", "", ""])
})

test("state directory", () => {
  const id = "io.github.ltecosta.screen-recorder"
  assert.strictEqual(Model.stateDirectory("/x/state/", "/home/u", id), "/x/state/omarchy/" + id)
  assert.strictEqual(Model.stateDirectory("", "/home/u", id), "/home/u/.local/state/omarchy/" + id)
  assert.strictEqual(Model.stateDirectory("relative", "/home/u", id), "/home/u/.local/state/omarchy/" + id)
  assert.strictEqual(Model.stateDirectory(undefined, "/home/u", id), "/home/u/.local/state/omarchy/" + id)
})

test("open panel count", () => {
  let panels = {}
  panels = Model.withPanel(panels, "a", false)
  panels = Model.withPanel(panels, "b", true)
  panels = Model.withPanel(panels, 3, "yes")
  assert.deepStrictEqual(plain(panels), { a: false, b: true, 3: false })
  assert.strictEqual(Model.openPanelCount(panels), 1)
  const before = panels
  panels = Model.withPanel(panels, "a", true)
  assert.strictEqual(Model.openPanelCount(panels), 2)
  assert.strictEqual(Model.openPanelCount(before), 1, "updates copy")
  panels = Model.withoutPanel(panels, "b")
  assert.deepStrictEqual(plain(panels), { a: true, 3: false })
  assert.strictEqual(Model.openPanelCount(Model.withoutPanel(panels, "missing")), 1)
})

test("every failed outcome has a message with English text", () => {
  const outcomes = ["cannotPause", "gone", "trashFailed", "refused", "omarchyBusy", "failed", "toggled", "anything"]
  assert.deepStrictEqual(outcomes.map(Model.outcomeMessage), ["service.cannotPause", "service.recordingGone", "service.trashFailed",
    "service.discardRefused", "service.omarchyBusy", "service.actionFailed", "service.actionFailed", "service.actionFailed"])
  for (const key of Object.keys(Model.MESSAGES)) {
    assert.match(key, /^service\.[A-Za-z]+$/)
    assert.ok(Model.messageFallback(key).length > 0, key)
  }
  for (const outcome of outcomes) assert.ok(Model.messageFallback(Model.outcomeMessage(outcome)).length > 0, outcome)
  for (const key of ["service.alreadyRecording", "service.discarded", "service.statusFailed", "service.startDropped"])
    assert.ok(Model.messageFallback(key).length > 0, key)
  assert.strictEqual(Model.messageFallback("service.nope"), "")
  assert.strictEqual(Model.messageFallback("toString"), "", "no prototype keys")
  assert.strictEqual(Model.messageFallback(undefined), "")
})

test("fillMessage", () => {
  assert.strictEqual(Model.fillMessage("Saved %1 in %2", ["a.mp4", "/v"]), "Saved a.mp4 in /v")
  assert.strictEqual(Model.fillMessage("%1 and %2", ["%2", "x"]), "%2 and x", "arguments are not re-expanded")
  assert.strictEqual(Model.fillMessage("%1 %3", ["a"]), "a %3")
  assert.strictEqual(Model.fillMessage("plain", null), "plain")
  assert.strictEqual(Model.fillMessage(undefined, []), "")
  assert.strictEqual(Model.fillMessage("<b>%1</b>", ["<i>x</i>"]), "<b><i>x</i></b>", "text passes as it is; the panel shows it as plain text")
})

test("launch options leave the webcam out when none is present", () => {
  const options = { desktopAudio: true, microphone: true, webcam: true, countdown: 5 }
  assert.deepStrictEqual(plain(Model.launchOptions(options, true)), options)
  assert.deepStrictEqual(plain(Model.launchOptions(options, false)), { ...options, webcam: false })
  assert.strictEqual(Model.launchOptions(options, "yes").webcam, false)
  assert.deepStrictEqual(plain(Model.startCommand(Model.launchOptions(options, false), false)),
    ["omarchy-capture-screenrecording", "--with-desktop-audio", "--with-microphone-audio"])
  assert.strictEqual(options.webcam, true, "the saved options are not changed")
})

test("markup-shaped file names pass through as text", () => {
  // A file name holds no "/", so its markup has no closing tags.
  const file = "/home/user/Videos/<img src=x onerror=alert(1)>screenrecording-<b>a<br>.mp4"
  const last = "/home/user/Videos/screenrecording-&lt;i&gt;&amp;.mp4"
  const status = parse({ ...recording, file, last, outputDir: "/home/user/<a href='x'>Videos</a>" })
  assert.deepStrictEqual([status.recording, status.file, status.last, status.outputDir],
    [true, file, last, "/home/user/<a href='x'>Videos</a>"])
  assert.strictEqual(Model.fileName(status.file), "<img src=x onerror=alert(1)>screenrecording-<b>a<br>.mp4")
  assert.strictEqual(Model.fileName(status.last), "screenrecording-&lt;i&gt;&amp;.mp4")
  assert.strictEqual(Model.isOmarchyRecording(status.file), false)
  assert.strictEqual(Model.isOmarchyRecording("/v/screenrecording-<b>a<br>.mp4"), true)
  assert.strictEqual(Model.fileName("/v/<script>\u0000.mp4"), "", "a NUL byte empties the name")
  const report = Model.stateReport(status, null, 0, 1000, null)
  assert.strictEqual(report.file, file)
  assert.strictEqual(JSON.parse(JSON.stringify(report)).file, file)
})

test("status reports another recorder and an Omarchy start in progress", () => {
  const idle = { recording: false, outputDir: "/v", freeBytes: 1, last: "", lastBytes: 0 }
  assert.deepStrictEqual([parse(idle).otherRecorder, parse(idle).starting], [false, false], "absent fields read as false")
  const other = parse({ ...idle, otherRecorder: true, starting: false })
  assert.deepStrictEqual([other.ok, other.recording, other.otherRecorder, other.starting], [true, false, true, false])
  const starting = parse({ ...idle, otherRecorder: false, starting: true })
  assert.deepStrictEqual([starting.otherRecorder, starting.starting], [false, true])
  const both = parse({ ...recording, otherRecorder: true, starting: true })
  assert.deepStrictEqual([both.recording, both.otherRecorder, both.starting], [true, true, true])
  for (const value of ["true", 1, null, {}]) {
    const odd = parse({ ...idle, otherRecorder: value, starting: value })
    assert.deepStrictEqual([odd.otherRecorder, odd.starting], [false, false], JSON.stringify(value))
  }
  assert.deepStrictEqual([Model.parseStatus("{").otherRecorder, Model.parseStatus("{").starting], [false, false])
})

test("startRefusal says when Omarchy's start toggle must not run", () => {
  const idle = parse({ recording: false, outputDir: "/v", freeBytes: 1, last: "", lastBytes: 0, otherRecorder: false, starting: false })
  assert.strictEqual(Model.startRefusal(idle), "")
  assert.strictEqual(Model.startRefusal(Model.idleStatus()), "service.statusFailed", "an unread status refuses")
  assert.strictEqual(Model.startRefusal(Model.parseStatus("{")), "service.statusFailed")
  assert.strictEqual(Model.startRefusal(null), "service.statusFailed")
  assert.strictEqual(Model.startRefusal(parse(recording)), "service.alreadyRecording")
  assert.strictEqual(Model.startRefusal({ ...plain(idle), starting: true }), "service.omarchyStarting")
  assert.strictEqual(Model.startRefusal({ ...plain(idle), otherRecorder: true }), "service.otherRecorder")
  assert.strictEqual(Model.startRefusal({ ...plain(idle), otherRecorder: true, starting: true }), "service.omarchyStarting")
  assert.strictEqual(Model.startRefusal({ ...plain(parse(recording)), otherRecorder: true }), "service.alreadyRecording")
  for (const key of ["service.omarchyStarting", "service.otherRecorder", "service.statusFailed", "service.alreadyRecording",
    "service.webcamTimeout"])
    assert.ok(Model.messageFallback(key).length > 0, key)
})

test("an idle pause record is kept as it is", () => {
  const idle = Model.emptyPause("")
  assert.strictEqual(Model.pauseFor(idle, ""), idle, "an idle read changes nothing, so nothing is rewritten")
  const odd = { key: "", paused: true, pausedSince: 5, pausedMs: 9 }
  assert.deepStrictEqual(plain(Model.pauseFor(odd, "")), plain(Model.emptyPause("")))
  assert.deepStrictEqual(plain(Model.pauseFor({ key: "", paused: false, pausedSince: 0, pausedMs: 4 }, "")), plain(Model.emptyPause("")))
  const saved = Model.parseState(Model.serializeState(null, Model.emptyPause("")))
  assert.strictEqual(Model.pauseFor(saved.pause, ""), saved.pause)
})

test("pidFileChanged tells a recording that began since a request", () => {
  assert.strictEqual(Model.pidFileChanged("", "4242\n"), true)
  assert.strictEqual(Model.pidFileChanged("4242\n", "5151\n"), true)
  assert.strictEqual(Model.pidFileChanged("4242\n", "4242"), false, "the same pid")
  assert.strictEqual(Model.pidFileChanged("4242", ""), false, "a pid file that went away")
  assert.strictEqual(Model.pidFileChanged("", ""), false)
  assert.strictEqual(Model.pidFileChanged(undefined, null), false)
  assert.strictEqual(Model.pidFileChanged(null, " \n"), false)
})
