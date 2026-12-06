import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import "ServiceLink.js" as ServiceLink

// Driver for service.smoke.sh: one Service, driven through a recording's life
// with fake commands first on PATH and a fake screen-recorder-ctl next to it.
// Prints "SMOKE ok - ..." or "SMOKE not ok - ..." per assertion and
// "SMOKE done <failures>" at the end.
ShellRoot {
  id: root

  readonly property string pluginId: "io.github.ltecosta.screen-recorder"
  readonly property string fakeDir: Quickshell.env("FAKE_DIR")
  readonly property string bin: Quickshell.env("SMOKE_BIN")
  readonly property string runtimeDir: Quickshell.env("XDG_RUNTIME_DIR")
  readonly property string stateDir: Quickshell.env("XDG_STATE_HOME") + "/omarchy/" + pluginId

  property int failures: 0
  property int step: -1
  property string stepName: ""
  property var waiting: null
  property var waitDeadline: 0
  property var service: null
  property var mark: ({})

  Component {
    id: serviceComponent
    Service { }
  }

  function newService() { return serviceComponent.createObject(root) }

  function check(condition, message) {
    if (!condition) failures++
    console.log("SMOKE " + (condition ? "ok" : "not ok") + " - " + stepName + ": " + message)
  }

  function ipc(method) {
    var answer = IpcRegistry.call(pluginId, method, [])
    return answer.ran ? answer.output : null
  }

  function stateIpc() {
    try { return JSON.parse(ipc("state")) } catch (error) { return {} }
  }

  function handlers() {
    return IpcRegistry.handlers.filter(function(handler) { return handler && handler.enabled && handler.target === root.pluginId }).length
  }

  function readFile(view) {
    view.reload()
    return view.text()
  }

  function callLines() { return readFile(callsFile).split("\n").filter(function(line) { return line !== "" }) }

  function countCalls(prefix) {
    return callLines().filter(function(line) { return line.indexOf(prefix) === 0 }).length
  }

  function hasCall(line) { return callLines().indexOf(line) >= 0 }

  function savedState() {
    try { return JSON.parse(readFile(stateFile)) } catch (error) { return null }
  }

  function writeFile(name, text) { exec(["sh", "-c", "printf '%s' \"$2\" > \"$1\"", "sh", fakeDir + "/" + name, text], null) }

  // then(output) after an argv command; one at a time.
  function exec(argv, then) {
    tool.then = then
    tool.command = argv
    tool.running = true
  }

  function setStatus(args, then) { exec([bin + "/set-status"].concat(args), then) }

  Process {
    id: tool
    property var then: null
    environment: ({ PATH: root.bin + ":" + Quickshell.env("PATH") })
    stdout: StdioCollector { id: toolOut; waitForEnd: true }
    onExited: function(_exitCode, _exitStatus) {
      var then = tool.then
      Qt.callLater(function() { if (then) then(toolOut.text) })
    }
  }

  FileView { id: callsFile; path: root.fakeDir + "/calls"; blockAllReads: true; preload: false; printErrors: false }
  FileView { id: stateFile; path: root.stateDir + "/state.json"; blockAllReads: true; preload: false; printErrors: false }

  // then() once predicate() holds; a check fails after `ms` otherwise.
  function waitFor(predicate, ms, what, then) {
    waitDeadline = Date.now() + ms
    waiting = { predicate: predicate, what: what, then: then }
  }

  function sleep(ms, then) {
    var until = Date.now() + ms
    waitFor(function() { return Date.now() >= until }, ms + 1000, "a pause", then)
  }

  Timer {
    interval: 25
    running: root.waiting !== null
    repeat: true
    onTriggered: {
      var wait = root.waiting
      var held = false
      try { held = wait.predicate() } catch (error) {}
      if (held) { root.waiting = null; wait.then(); return }
      if (Date.now() < root.waitDeadline) return
      root.waiting = null
      root.check(false, "timed out waiting for " + wait.what)
      root.next()
    }
  }

  Timer {
    interval: 120000
    running: true
    onTriggered: { root.check(false, "the run timed out"); console.log("SMOKE done " + root.failures); Qt.quit() }
  }

  Component.onCompleted: Qt.callLater(next)

  function next() {
    step++
    if (step >= steps.length) { console.log("SMOKE done " + failures); Qt.quit(); return }
    stepName = steps[step].name
    steps[step].run()
  }

  property var steps: [
    { name: "idle start", run: function() {
      root.service = root.newService()
      var svc = root.service
      root.waitFor(function() { return svc.status.ok && svc.ipcReady && svc.stateDirReady }, 5000, "the service to load", function() {
        root.check(ServiceLink.current() === svc, "the service registers itself in ServiceLink")
        root.check(svc.mode === "idle" && svc.recordedMs === 0 && !svc.busy && svc.countdownLeft === 0, "idle (" + svc.mode + ")")
        root.check(svc.status.last === "/videos/screenrecording-old.mp4" && svc.status.freeBytes === 5000000000,
          "the idle status carries the last recording and free space")
        root.check(root.handlers() === 1, "one IPC handler for the plugin (" + root.handlers() + ")")
        root.check(root.stateIpc().mode === "idle", "state() reports idle")
        root.waitFor(function() { return svc.hasWebcam }, 2000, "the webcam check", function() {
          root.check(root.countCalls("ctl status") === 1, "one status read at start (" + root.countCalls("ctl status") + ")")
          root.next()
        })
      })
    } },

    { name: "idle polling", run: function() {
      root.sleep(4500, function() {
        root.check(root.countCalls("ctl status") === 1, "no status read while idle and the pid file unchanged ("
          + root.countCalls("ctl status") + ")")
        root.next()
      })
    } },

    { name: "a pid file appears", run: function() {
      var svc = root.service
      root.setStatus(["recording", "4242", "555", "10", "gpu-screen-recorder", "true"], function() {
        root.waitFor(function() { return svc.status.recording }, 3000, "the recording to show", function() {
          root.check(root.countCalls("ctl status") === 2, "the pid file change triggered one status read")
          root.check(svc.mode === "recording" && svc.recordingKey === "4242:555", "recording " + svc.recordingKey)
          root.check(svc.recordedMs >= 9500 && svc.recordedMs < 13000, "the clock starts at the recorder's age (" + svc.recordedMs + ")")
          root.mark.startedAt = svc.startedAt
          root.next()
        })
      })
    } },

    { name: "the clock", run: function() {
      var svc = root.service
      var before = svc.recordedMs
      root.sleep(2200, function() {
        root.check(svc.recordedMs - before >= 1500 && svc.recordedMs - before <= 3500, "it ticks (" + before + " -> " + svc.recordedMs + ")")
        root.check(svc.startedAt === root.mark.startedAt, "the start time stays fixed across status reads")
        root.next()
      })
    } },

    { name: "start refused while recording", run: function() {
      var svc = root.service
      root.check(svc.start(false) === false && svc.messageIsError && svc.message !== "", "start says a recording runs (" + svc.message + ")")
      root.check(root.countCalls("capture") === 0, "nothing ran")
      root.next()
    } },

    { name: "webcam resize", run: function() {
      var svc = root.service
      root.check(svc.resizeWebcam("huge") === false, "an unknown step is refused")
      root.check(svc.resizeWebcam("larger") === true, "larger is accepted")
      root.waitFor(function() { return root.hasCall("omarchy-capture-webcam-resize larger") }, 2000, "the resize call", function() {
        root.check(true, "omarchy-capture-webcam-resize larger ran")
        root.next()
      })
    } },

    { name: "pause", run: function() {
      var svc = root.service
      root.check(svc.togglePause() === true && svc.busy, "pause starts and the service is busy")
      root.waitFor(function() { return !svc.busy && svc.mode === "paused" }, 3000, "the pause", function() {
        root.check(root.hasCall("ctl pause 4242 555"), "screen-recorder-ctl pause ran with pid and start ticks")
        var saved = root.savedState()
        root.check(saved && saved.pause.key === "4242:555" && saved.pause.paused === true && saved.pause.pausedSince > 0,
          "the pause is saved (" + JSON.stringify(saved) + ")")
        root.check(root.stateIpc().mode === "paused", "state() reports paused")
        root.exec(["stat", "-c", "%a", root.stateDir], function(out) {
          root.check(out.trim() === "700", "the state directory is private (" + out.trim() + ")")
          var frozen = svc.recordedMs
          root.sleep(1500, function() {
            root.check(Math.abs(svc.recordedMs - frozen) < 50, "the clock is frozen while paused (" + frozen + " -> " + svc.recordedMs + ")")
            root.next()
          })
        })
      })
    } },

    { name: "a reloaded service keeps the pause", run: function() {
      var old = root.service
      var pausedSince = old.pause.pausedSince
      root.service = root.newService()
      var svc = root.service
      old.destroy()
      root.waitFor(function() { return svc.status.recording && svc.ipcReady && root.handlers() === 1 }, 5000, "the new service", function() {
        root.check(ServiceLink.current() === svc, "the new service is registered")
        root.check(svc.mode === "paused" && svc.pause.pausedSince === pausedSince, "still paused since the same moment")
        root.check(svc.options.desktopAudio === true && svc.options.countdown === 0, "the options are read back")
        root.next()
      })
    } },

    { name: "resume", run: function() {
      var svc = root.service
      root.sleep(500, function() {
        svc.togglePause()
        root.waitFor(function() { return !svc.busy && svc.mode === "recording" }, 3000, "the resume", function() {
          var wall = Date.now() - svc.startedAt
          root.check(svc.pause.pausedMs >= 2000, "the paused time is kept (" + svc.pause.pausedMs + " ms)")
          root.check(svc.recordedMs <= wall - 2000 && svc.recordedMs >= wall - svc.pause.pausedMs - 1500,
            "the clock leaves out the paused time (" + svc.recordedMs + " of " + wall + ")")
          var saved = root.savedState()
          root.check(saved && saved.pause.paused === false && saved.pause.pausedMs === svc.pause.pausedMs, "the resume is saved")
          root.check(root.countCalls("ctl pause 4242 555") === 2, "two pause toggles ran")
          root.next()
        })
      })
    } },

    { name: "a recorder that cannot pause", run: function() {
      var svc = root.service
      root.setStatus(["recording", "4242", "555", "20", "wf-recorder", "false"], function() {
        svc.refresh()
        root.waitFor(function() { return svc.status.backend === "wf-recorder" }, 3000, "the wf-recorder status", function() {
          var pauses = root.countCalls("ctl pause")
          root.check(svc.togglePause() === false && svc.messageIsError, "pause is refused (" + svc.message + ")")
          root.check(root.countCalls("ctl pause") === pauses, "nothing ran")
          root.check(svc.resizeWebcam("smaller") === false, "no webcam resize without the overlay")
          root.setStatus(["recording", "4242", "555", "20", "gpu-screen-recorder", "true"], function() {
            svc.refresh()
            root.waitFor(function() { return svc.status.canPause }, 3000, "the gpu-screen-recorder status", function() {
              root.writeFile("pause-code", "1")
              root.waitFor(function() { return !tool.running }, 2000, "the write", function() {
                svc.togglePause()
                root.waitFor(function() { return !svc.busy && svc.messageIsError }, 3000, "the failed pause", function() {
                  root.check(svc.mode === "recording", "a recorder that is gone does not count as paused (" + svc.message + ")")
                  root.writeFile("pause-code", "0")
                  root.waitFor(function() { return !tool.running }, 2000, "the write", root.next)
                })
              })
            })
          })
        })
      })
    } },

    { name: "stop", run: function() {
      var svc = root.service
      root.check(svc.stop() === true && svc.busy, "stop starts and the service is busy")
      root.waitFor(function() { return svc.mode === "idle" && !svc.busy }, 5000, "the stop", function() {
        root.check(root.hasCall("capture --stop-recording"), "omarchy-capture-screenrecording --stop-recording ran")
        root.check(svc.recordedMs === 0 && svc.pause.key === "", "the clock and the pause are reset")
        var saved = root.savedState()
        root.check(saved && saved.pause.key === "", "the reset pause is saved")
        root.check(svc.stop() === false, "a second stop does nothing")
        root.next()
      })
    } },

    { name: "start", run: function() {
      var svc = root.service
      root.check(svc.setOption("microphone", true) && svc.setOption("webcam", false) && !svc.setOption("countdown", 4)
        && !svc.setOption("volume", 1) && !svc.setOption("webcam", "yes"), "options are checked")
      root.writeFile("next-recording", "5151 777")
      root.waitFor(function() { return !tool.running }, 2000, "the write", function() {
        root.check(svc.start(true) === true && svc.busy, "start launches and the service is busy")
        root.check(svc.start(true) === false, "a second start while the first runs is refused")
        root.waitFor(function() { return svc.mode === "recording" && !svc.busy }, 5000, "the new recording", function() {
          root.check(root.hasCall("capture --fullscreen --with-desktop-audio --with-microphone-audio"), "the start argv carries the options")
          root.check(root.countCalls("capture --fullscreen") === 1, "it ran once")
          root.check(svc.recordingKey === "5151:777", "the new recording is followed (" + svc.recordingKey + ")")
          var saved = root.savedState()
          root.check(saved && saved.options.microphone === true && saved.options.desktopAudio === true, "the options are saved")
          root.next()
        })
      })
    } },

    { name: "discard", run: function() {
      var svc = root.service
      root.check(svc.discard() === true && svc.busy, "discard starts")
      root.waitFor(function() { return svc.mode === "idle" && !svc.busy }, 5000, "the discard", function() {
        root.check(root.hasCall("ctl discard 5151 777"), "screen-recorder-ctl discard ran with pid and start ticks")
        root.waitFor(function() { return root.hasCall("omarchy-notification-send Recording discarded; moved to the Trash") }, 2000,
          "the notice", function() {
            root.check(svc.message !== "" && !svc.messageIsError, "the panel message says so (" + svc.message + ")")
            root.next()
          })
      })
    } },

    { name: "countdown", run: function() {
      var svc = root.service
      svc.cycleCountdown()
      root.check(svc.options.countdown === 3, "the countdown cycles to 3 s")
      var starts = root.countCalls("capture")
      root.check(svc.start(false) === true && svc.mode === "countdown" && svc.countdownLeft === 3, "start counts down")
      root.check(root.stateIpc().countdown === 3, "state() reports the countdown")
      root.sleep(1300, function() {
        root.check(svc.countdownLeft === 2, "one second later 2 s are left (" + svc.countdownLeft + ")")
        root.check(svc.cancelCountdown() === true && svc.mode === "idle", "cancel ends it")
        root.sleep(2500, function() {
          root.check(root.countCalls("capture") === starts, "a cancelled countdown starts nothing")
          root.writeFile("next-recording", "6161 888")
          root.waitFor(function() { return !tool.running }, 2000, "the write", function() {
            var began = Date.now()
            root.ipc("start")
            root.check(svc.mode === "countdown", "the start IPC counts down too")
            root.waitFor(function() { return svc.mode === "recording" }, 6000, "the delayed start", function() {
              root.check(Date.now() - began >= 2800, "the start waited the countdown (" + (Date.now() - began) + " ms)")
              root.check(root.hasCall("capture --with-desktop-audio --with-microphone-audio"), "a region start ran")
              root.next()
            })
          })
        })
      })
    } },

    { name: "IPC", run: function() {
      var svc = root.service
      var state = root.stateIpc()
      root.check(state.mode === "recording" && state.recording === true && state.backend === "gpu-screen-recorder"
        && state.options.countdown === 3, "state() describes the recording (" + JSON.stringify(state) + ")")
      root.ipc("pause")
      root.waitFor(function() { return svc.mode === "paused" && !svc.busy }, 3000, "the IPC pause", function() {
        root.ipc("pause")
        root.ipc("resume")
        root.waitFor(function() { return svc.mode === "recording" && !svc.busy }, 3000, "the IPC resume", function() {
          root.check(root.countCalls("ctl pause 6161 888") === 2, "pause while paused does nothing")
          root.ipc("open"); root.ipc("close"); root.ipc("toggle")
          root.ipc("stop")
          root.waitFor(function() { return svc.mode === "idle" && !svc.busy }, 5000, "the IPC stop", function() {
            root.check(root.hasCall("omarchy-shell shell summon " + root.pluginId) && root.hasCall("omarchy-shell shell hide " + root.pluginId)
              && root.hasCall("omarchy-shell shell toggle " + root.pluginId), "panel IPC goes through the shell")
            root.next()
          })
        })
      })
    } },

    { name: "panels and openers", run: function() {
      var svc = root.service
      var checks = root.countCalls("omarchy-hw-webcam")
      var reads = root.countCalls("ctl status")
      svc.reportPanel("left", false)
      svc.reportPanel("right", true)
      svc.reportPanel("right", true)
      root.check(svc.openPanels === 1, "one open panel")
      svc.forgetPanel("right")
      root.check(svc.openPanels === 0 && Object.keys(svc.panels).length === 1, "a forgotten panel no longer counts")
      root.check(svc.openLast() && svc.openFolder(), "open the last recording and its folder")
      root.waitFor(function() {
        return root.countCalls("omarchy-hw-webcam") === checks + 1 && root.countCalls("ctl status") === reads + 1
          && root.hasCall("omaview open /videos/screenrecording-old.mp4") && root.hasCall("setsid uwsm-app -- xdg-open /videos")
      }, 3000, "the panel's checks and the openers", function() {
        root.check(true, "a panel opening checks the webcam and the status once; the openers ran")
        root.next()
      })
    } }
  ]
}
