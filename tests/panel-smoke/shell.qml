import QtQuick
import Quickshell
import qs.Commons
import "Model.js" as Model
import "ServiceLink.js" as ServiceLink

// Driver for panel.smoke.sh: Panel.qml under a stand-in bar, bound to a stub
// service that exposes exactly the contract members in contract.txt (passed
// as SMOKE_CONTRACT). The stub is a Proxy: a member Panel.qml reads that the
// contract lacks is recorded and fails the run, and every function call is
// logged, so the test sees which service action each panel action takes.
// Prints "SMOKE ok - ..." or "SMOKE not ok - ..." per assertion and
// "SMOKE done <failures>" at the end.
ShellRoot {
  id: root

  readonly property string moduleName: "io.github.ltecosta.screen-recorder"
  readonly property var contract: parseContract(Quickshell.env("SMOKE_CONTRACT"))
  // A file name and folder shaped like markup; a name holds no slash.
  readonly property string markupDir: "/tmp/<i>dir<i>"
  readonly property string markupFile: markupDir + "/<img src=x>screenrecording-<b>a<b>.mp4"
  // English strings the checks compare with (the run has no language set).
  readonly property string none: "\u2014"

  property int failures: 0
  property int step: -1
  property string stepName: ""
  property var calls: []
  property var unknown: []
  property var panel: null
  property var linkedPanel: null

  Component {
    id: barComponent
    QtObject {
      property var target: null
      property bool replacement: false
      property QtObject shell: QtObject {
        property var lookup: null
        function serviceFor(id) { return lookup && !lookup.replacement && id === root.moduleName ? lookup.target : null }
      }
      property color foreground: "white"
      property color barForeground: "white"
      property color urgent: "red"
      property string fontFamily: "monospace"
      property bool vertical: false
      property int barSize: 30
      property bool foregroundAnimationEnabled: false
      function showTooltip(_item, _text) {}
      function hideTooltip(_item) {}
      function switchPanelFrom(_item, _direction) { return false }
      Component.onCompleted: shell.lookup = this
    }
  }

  Component {
    id: panelComponent
    Panel { }
  }

  // The bar's row the widgets sit in: Qt computes an item's visibility from
  // its parent item, so a parentless widget, once hidden, never shows again.
  Item { id: host }

  property var bar: barComponent.createObject(root)
  property var replacementBar: barComponent.createObject(root, { replacement: true })

  function parseContract(text) {
    var members = { property: [], function: [] }
    String(text || "").split(",").forEach(function(entry) {
      var parts = entry.split(":")
      if (parts.length === 2 && members[parts[0]]) members[parts[0]].push(parts[1])
    })
    return members
  }

  function check(condition, message) {
    if (!condition) failures++
    console.log("SMOKE " + (condition ? "ok" : "not ok") + " - " + stepName + ": " + message)
  }

  // ---------- Stub service ----------

  // A status as screen-recorder-ctl reports it, made-up values.
  function makeStatus(kind) {
    var status = Model.idleStatus()
    status.ok = true
    status.outputDir = "/tmp/videos"
    status.freeBytes = 234500000000
    if (kind !== "idle-empty") {
      status.last = "/tmp/videos/screenrecording-2026-12-06_13-20-11.mp4"
      status.lastBytes = 48200000
    }
    if (["recording", "paused", "recording-av", "wf-recorder", "markup"].indexOf(kind) >= 0) {
      status.recording = true
      status.pid = 4242
      status.startTicks = 1000
      status.backend = kind === "wf-recorder" ? "wf-recorder" : "gpu-screen-recorder"
      status.canPause = status.backend === "gpu-screen-recorder"
      status.elapsed = 247
      status.file = "/tmp/videos/screenrecording-2026-12-06_13-41-02.mp4"
      status.bytes = 61400000
      status.desktopAudio = true
      status.microphone = kind === "recording-av"
      status.webcam = kind === "recording-av"
    }
    if (kind === "markup") {
      status.file = root.markupFile
      status.outputDir = root.markupDir
    }
    return status
  }

  // The values of the contract's properties for one scenario.
  function scenario(kind) {
    var status = makeStatus(kind)
    var pause = Model.emptyPause(Model.recordingKey(status))
    if (kind === "paused") pause = Model.pausedAt(pause, Date.now() - 5000)
    var countdown = kind === "countdown" ? 3 : 0
    return {
      status: status,
      options: Model.normalizeOptions({ desktopAudio: true, microphone: false, webcam: false, countdown: 3 }),
      pause: pause,
      mode: Model.mode(status, pause, countdown),
      recordedMs: status.recording ? 247000 : 0,
      countdownLeft: countdown,
      busy: false,
      message: kind === "markup" ? "<b>bold</b> <img src=\"https://example.invalid/m.png\">" : "",
      messageIsError: false,
      microphoneMuted: false,
      microphoneAvailable: true,
      hasWebcam: true,
      openPanels: 0
    }
  }

  // Exactly the contract: its properties from `values`, its functions as
  // recorders. Reading any other member is recorded in `unknown`.
  function stub(values) {
    var target = {}
    var extra = Object.keys(values).filter(function(key) { return root.contract.property.indexOf(key) < 0 })
    if (extra.length) check(false, "the scenario sets members outside the contract: " + extra.join(", "))
    root.contract.property.forEach(function(name) {
      if (!(name in values)) check(false, "the scenario lacks the contract property " + name)
      target[name] = values[name]
    })
    root.contract.function.forEach(function(name) {
      target[name] = function() {
        root.calls.push({ name: name, args: Array.prototype.slice.call(arguments) })
        return true
      }
    })
    return new Proxy(target, {
      get: function(object, key) {
        if (typeof key === "string" && !(key in object) && root.unknown.indexOf(key) < 0) {
          root.unknown.push(key)
          console.log("SMOKE note - Panel.qml read the service member \"" + key + "\", which the contract lacks")
        }
        return object[key]
      }
    })
  }

  function use(kind) {
    calls = []
    bar.target = stub(scenario(kind))
  }

  function called(name) {
    return calls.filter(function(call) { return call.name === name })
  }

  function names() { return calls.map(function(call) { return call.name }).join(",") }

  // ---------- Panel inspection ----------

  function find(item, predicate, depth) {
    if (!item || depth > 60) return null
    try { if (predicate(item)) return item } catch (error) {}
    var kids = item.children || []
    for (var i = 0; i < kids.length; i++) {
      var found = find(kids[i], predicate, depth + 1)
      if (found) return found
    }
    return null
  }

  function findAll(item, predicate, depth, into) {
    if (!item || depth > 60) return into
    try { if (predicate(item)) into.push(item) } catch (error) {}
    var kids = item.children || []
    for (var i = 0; i < kids.length; i++) findAll(kids[i], predicate, depth + 1, into)
    return into
  }

  function barButton() {
    return find(panel, function(item) { return item.labelText !== undefined && item.activeColor !== undefined }, 0)
  }

  function texts() {
    return findAll(panel, function(item) { return item.textFormat !== undefined && typeof item.text === "string" }, 0, [])
  }

  // Every row and button the keyboard cursor stops on, in the body only.
  function bodyStops() {
    return panel.navigationItems().filter(function(item) { return panel.inContent(item) })
  }

  // Each body stop stepped down, up and activated, as h, l and Enter do.
  function driveBody() {
    bodyStops().forEach(function(item) {
      if (typeof item.keyboardAdjust === "function") { item.keyboardAdjust(-1); item.keyboardAdjust(1) }
      item.keyboardActivate()
    })
  }

  function sameList(a, b) { return JSON.stringify(a) === JSON.stringify(b) }

  // ---------- Steps ----------

  function next() {
    step++
    if (step >= steps.length) { finish(); return }
    stepName = steps[step].name
    try {
      steps[step].run()
    } catch (error) {
      check(false, "threw " + error)
    }
    // A step may ask for time before the next one (a deferred destruction).
    var following = steps[step + 1]
    stepTimer.interval = following && following.delay ? following.delay : 1
    stepTimer.restart()
  }

  Timer {
    id: stepTimer
    onTriggered: root.next()
  }

  function finish() {
    stepName = "contract"
    check(unknown.length === 0, "Panel.qml reads only contract members" + (unknown.length ? " (also: " + unknown.join(", ") + ")" : ""))
    console.log("SMOKE done " + failures)
    Qt.quit()
  }

  property var steps: [
    { name: "contract list", run: function() {
      root.check(root.contract.property.length >= 10 && root.contract.function.length >= 10,
        "SMOKE_CONTRACT lists the contract (" + root.contract.property.length + " properties, " + root.contract.function.length + " functions)")
    } },

    { name: "no service", run: function() {
      root.panel = panelComponent.createObject(host, { bar: root.bar })
      root.check(root.panel !== null && root.panel.service === null, "the widget builds without a service")
      root.check(root.panel.mode === "idle" && !root.panel.controlsEnabled, "and shows a neutral idle state with its controls off")
      root.panel.open()
      root.check(root.panel.tiles.every(function(tile) { return tile.value === root.none }),
        "every tile reads none (" + root.panel.tiles.map(function(tile) { return tile.value }).join(" ") + ")")
      root.panel.close()
    } },

    { name: "idle", run: function() {
      root.use("idle")
      var p = root.panel
      root.check(p.service === root.bar.target && p.mode === "idle", "the widget takes the service from its bar's shell (" + p.mode + ")")
      p.open()
      root.check(root.called("reportPanel").some(function(call) { return call.args[1] === true }), "opening reports the panel open")
      root.check(root.sameList(p.footerKeys, ["region", "fullscreen"]), "the footer offers Region and Full screen")
      root.check(root.barButton().labelText === "" && root.barButton().active === false, "the bar shows the glyph alone, not active")
      root.check(root.bodyStops().length === 5, "five cursor stops: three switches, the countdown and the last recording (" + root.bodyStops().length + ")")
      root.calls = []
      root.driveBody()
      var options = root.called("setOption").map(function(call) { return call.args[0] })
      root.check(["desktopAudio", "microphone", "webcam", "countdown"].every(function(name) { return options.indexOf(name) >= 0 }),
        "the rows set each start option (" + options.join(",") + ")")
      root.check(root.called("cycleCountdown").length === 1 && root.called("openLast").length === 1,
        "Enter cycles the countdown and opens the last recording (" + root.names() + ")")
      root.calls = []
      p.textKey("o")
      root.check(root.called("openLast").length === 1, "o opens the last recording")
      p.startRecording(false)
      root.check(root.called("start").length === 1 && root.called("start")[0].args[0] === false && !p.opened,
        "Region closes the panel, then starts a region recording (" + root.names() + ", open " + p.opened + ")")
    } },

    { name: "idle without recordings", run: function() {
      root.use("idle-empty")
      var p = root.panel
      p.open()
      root.check(p.tiles[0].value === root.none, "LAST reads none")
      root.calls = []
      p.textKey("o")
      root.check(root.called("openFolder").length === 1, "o opens the folder instead")
      p.startRecording(true)
      root.check(root.called("start").length === 1 && root.called("start")[0].args[0] === true, "Full screen starts a full-screen recording")
    } },

    { name: "hidden while idle", run: function() {
      root.use("idle")
      var p = root.panel
      p.settings = { showWhenIdle: false }
      root.check(p.visible === false, "showWhenIdle false hides the idle widget")
      root.use("recording")
      root.check(p.visible === true, "a recording shows it again")
      p.settings = ({})
    } },

    { name: "countdown", run: function() {
      root.use("countdown")
      var p = root.panel
      p.open()
      root.check(p.mode === "countdown" && root.sameList(p.footerKeys, ["cancel"]), "the footer offers Cancel")
      root.check(root.barButton().labelText === "3" && root.barButton().active, "the bar shows the seconds left, active")
      root.calls = []
      p.textKey("c")
      root.check(root.called("cancelCountdown").length === 1, "c cancels the countdown")
      p.close()
    } },

    { name: "recording", run: function() {
      root.use("recording")
      var p = root.panel
      p.open()
      var clock = Model.clock(247000)
      root.check(p.mode === "recording" && root.barButton().labelText === clock && root.barButton().active,
        "the bar shows the clock " + clock + ", active (" + root.barButton().labelText + ")")
      var button = root.barButton()
      var clockLabel = root.find(button, function(item) { return item.text === clock && item.textFormat !== undefined }, 0)
      root.check(clockLabel !== null && clockLabel.visible && clockLabel.x >= button.canvasSize - button.iconInset
        && button.implicitWidth > button.slotSize, "the clock follows the glyph and widens the button")
      root.check(root.sameList(p.footerKeys, ["pause", "stop", "discard"]), "the footer offers Pause, Stop and Discard")
      root.check(p.tiles[0].value === clock && p.tiles[0].alert === true, "the TIME tile shows the clock in the alert colour")
      root.calls = []
      root.driveBody()
      root.check(root.called("openFolder").length === 1, "Enter on the file row opens its folder (" + root.names() + ")")
      root.calls = []
      p.togglePause()
      root.check(root.called("togglePause").length === 1, "Pause asks the service to pause")
      p.discardRecording()
      root.check(root.called("discard").length === 0 && p.discardArmed, "the first Discard only arms it")
      p.discardRecording()
      root.check(root.called("discard").length === 1 && !p.discardArmed, "the second one discards")
      p.stopRecording()
      root.check(root.called("stop").length === 1, "Stop & save asks the service to stop")
      root.calls = []
      p.textKey("p"); p.textKey("s"); p.textKey("o")
      root.check(root.names() === "togglePause,stop,openFolder", "p, s and o pause, stop and open the folder (" + root.names() + ")")
      root.bar.vertical = true
      root.check(root.barButton().labelText === "", "a vertical bar shows the glyph alone")
      root.bar.vertical = false
      p.close()
    } },

    { name: "paused", run: function() {
      root.use("paused")
      var p = root.panel
      p.open()
      root.check(p.mode === "paused" && root.barButton().dimmed && !root.barButton().active, "the bar dims the paused clock")
      var pause = root.find(p, function(item) { return item.key === "pause" && item.text !== undefined }, 0)
      root.check(pause !== null && pause.text === "Resume", "the footer offers Resume")
      p.close()
    } },

    { name: "microphone and webcam", run: function() {
      root.use("recording-av")
      var p = root.panel
      p.open()
      root.check(root.bodyStops().length === 3, "three cursor stops: file, microphone, webcam (" + root.bodyStops().length + ")")
      root.calls = []
      root.driveBody()
      var sizes = root.called("resizeWebcam").map(function(call) { return call.args[0] })
      root.check(root.called("toggleMicrophoneMute").length >= 1, "the microphone row toggles the mute")
      root.check(sizes.indexOf("smaller") >= 0 && sizes.indexOf("larger") >= 0 && sizes.length === 3,
        "the webcam row resizes the overlay with h, l and Enter (" + sizes.join(",") + ")")
      root.calls = []
      p.textKey("m")
      root.check(root.called("toggleMicrophoneMute").length === 1, "m toggles the mute")
      p.close()
    } },

    { name: "wf-recorder", run: function() {
      root.use("wf-recorder")
      var p = root.panel
      p.open()
      root.calls = []
      p.togglePause()
      p.textKey("p")
      root.check(root.called("togglePause").length === 0, "pausing is not offered to wf-recorder")
      var pause = root.find(p, function(item) { return item.key === "pause" && item.available !== undefined }, 0)
      root.check(pause !== null && pause.available === false && pause.unavailableText !== "", "Pause is unavailable, with a reason on hover")
      root.check(p.tooltip().indexOf(p.clockText) >= 0 && p.tooltip().indexOf("Middle") < 0, "the bar tooltip offers no middle-click pause")
      p.close()
    } },

    { name: "markup in names", run: function() {
      root.use("markup")
      var p = root.panel
      p.open()
      var marked = root.texts().filter(function(item) { return item.visible && item.text.indexOf("<") >= 0 })
      root.check(marked.length >= 3, "the file name, its folder and the message are shown (" + marked.length + " texts)")
      var rich = marked.filter(function(item) { return item.textFormat !== Text.PlainText })
      root.check(rich.length === 0, "every one of them is plain text" + (rich.length ? " (not: " + rich.map(function(item) { return item.text }).join(" | ") + ")" : ""))
      root.check(marked.some(function(item) { return item.text === Model.fileName(root.markupFile) }), "the file name is shown as it is")
      p.close()
    } },

    { name: "replacement bar", run: function() {
      var linked = root.stub(root.scenario("recording"))
      root.linkedPanel = panelComponent.createObject(host, { bar: root.replacementBar })
      root.check(root.linkedPanel.service === null, "a widget under a replacement bar starts without a service")
      ServiceLink.register(linked)
      root.check(root.linkedPanel.service === linked && root.linkedPanel.mode === "recording", "it takes the service ServiceLink.js holds")
    } },

    { name: "teardown", run: function() {
      root.calls = []
      root.panel.destroy()
      root.panel = null
    } },

    { name: "teardown", delay: 300, run: function() {
      root.check(root.called("forgetPanel").length === 1, "a destroyed widget forgets its panel (" + root.names() + ")")
    } }
  ]

  Timer {
    interval: 60000
    running: true
    onTriggered: { root.check(false, "the run timed out"); console.log("SMOKE done " + root.failures); Qt.quit() }
  }

  Component.onCompleted: stepTimer.restart()
}
