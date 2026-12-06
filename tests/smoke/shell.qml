import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import "ServiceLink.js" as ServiceLink
import "Model.js" as Model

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
  // Starts fired from inside the service's reading / webcamChecking change,
  // the moment a read or check ends and before its answer is handled.
  property bool armRead: false
  property bool armWebcam: false
  property var armedAnswer: null

  Connections {
    target: root.service
    ignoreUnknownSignals: true
    function onReadingChanged() {
      if (root.armRead && !root.service.reading) { root.armRead = false; root.armedAnswer = root.service.start(false) }
    }
    function onWebcamCheckingChanged() {
      if (root.armWebcam && !root.service.webcamChecking) { root.armWebcam = false; root.armedAnswer = root.service.start(false) }
    }
  }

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

  // set-status with environment assignments such as "OTHER=true" or "NOPID=1".
  function setStatusWith(assignments, args, then) { exec(["env"].concat(assignments, [bin + "/set-status"], args), then) }

  // then() once the service has read a plain idle status.
  function toIdle(then) {
    var svc = service
    setStatus(["idle"], function() {
      svc.refresh()
      waitFor(function() { return svc.status.ok && svc.mode === "idle" && !svc.status.otherRecorder && !svc.status.starting && !svc.busy },
        3000, "a plain idle status", then)
    })
  }

  // then() after a start that a stale cached status must not refuse: it is
  // accepted, launches Omarchy's start (next-recording "none": nothing
  // records), keeps the service busy while that start runs, and frees it once
  // a later read shows no start under way.
  function launchedStart(what, then) {
    var svc = service
    var starts = countCalls("capture")
    svc.notice("", [], false)
    var accepted = svc.start(false)
    check(accepted === true, what + ": the start is accepted (" + svc.message + ")")
    waitFor(function() { return countCalls("capture") > starts }, svc.options.countdown * 1000 + 4000, what + ": the launch", function() {
      check(svc.busy && svc.messageKey === "", what + ": launched, busy while Omarchy's start runs, no refusal (" + svc.message + ")")
      waitFor(function() { return !svc.busy }, 9000, what + ": the service to be free again", then)
    })
  }

  // then() after a start that the fresh status read refuses with `key`,
  // checking that start() accepted the request and nothing was launched.
  function refusedStart(key, what, then) {
    var svc = service
    var starts = countCalls("capture")
    var accepted = svc.start(false)
    check(accepted === true && svc.busy, what + ": the start waits for its checks")
    waitFor(function() { return !svc.busy && svc.messageKey === key }, 3000, what + " to be refused", function() {
      check(svc.messageIsError && svc.message === Model.messageFallback(key), what + " is refused (" + svc.message + ")")
      check(countCalls("capture") === starts, what + ": nothing was launched")
      then()
    })
  }

  // then() once a fake's file holds `text` ("" removes it).
  function fakeFile(name, text, then) {
    var argv = text === "" ? ["rm", "-f", fakeDir + "/" + name] : ["sh", "-c", "printf '%s' \"$2\" > \"$1\"", "sh", fakeDir + "/" + name, text]
    exec(argv, function(_out) { then() })
  }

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
    interval: 300000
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

  function startBody() {
    var svc = root.service
    root.writeFile("next-recording", "5151 777")
    root.waitFor(function() { return !tool.running }, 2000, "the write", function() {
      root.check(svc.start(true) === true && svc.busy, "start launches and the service is busy")
      root.check(svc.start(true) === false, "a second start while the first runs is refused")
      root.waitFor(function() { return svc.mode === "recording" && !svc.busy }, 5000, "the new recording", function() {
        root.check(root.hasCall("capture --fullscreen --with-desktop-audio --with-microphone-audio"),
          "the start argv carries the options, without the missing webcam")
        root.check(root.countCalls("capture --fullscreen") === 1, "it ran once")
        root.check(svc.recordingKey === "5151:777", "the new recording is followed (" + svc.recordingKey + ")")
        var saved = root.savedState()
        root.check(saved && saved.options.microphone === true && saved.options.desktopAudio === true && saved.options.webcam === true,
          "the options are saved, the webcam one kept")
        root.check(!svc.hasWebcam, "the start's check found no webcam")
        // Plugged back in, unseen until the next start checks.
        root.fakeFile("webcam", "1", root.next)
      })
    })
  }

  // The rest of "a start as a webcam check ends", once the armed start ran.
  function webcamArmed() {
    var svc = service
    var starts = mark.webcamStarts
    root.check(root.armedAnswer === true, "the start is accepted")
    root.waitFor(function() { return root.countCalls("capture") > starts }, 4000, "the launch", function() {
      var lines = root.callLines().filter(function(line) { return line.indexOf("capture") === 0 })
      root.check(lines[lines.length - 1] === "capture --with-desktop-audio --with-microphone-audio --with-webcam" && svc.hasWebcam,
        "the ended check's late answer does not drop the webcam (" + lines[lines.length - 1] + ")")
      root.fakeFile("webcam-delay", "", function() {
        root.waitFor(function() { return !svc.busy }, 9000, "the start to end", root.next)
      })
    })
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

    { name: "a refused discard keeps the pause", run: function() {
      var svc = root.service
      svc.togglePause()
      root.waitFor(function() { return !svc.busy && svc.mode === "paused" }, 3000, "the pause", function() {
        var since = svc.pause.pausedSince
        root.fakeFile("discard-code", "5", function() {
          root.check(svc.discard() === true, "discard runs")
          root.waitFor(function() { return !svc.busy && svc.messageKey !== "" }, 3000, "the refusal", function() {
            root.check(svc.messageKey === "service.discardRefused" && svc.messageIsError
              && svc.message === "Not discarded: the recording's file is not one Omarchy named", "exit 5 says why (" + svc.message + ")")
            root.sleep(300, function() {
              var saved = root.savedState()
              root.check(svc.mode === "paused" && svc.pause.pausedSince === since && svc.status.recording,
                "the recording is still shown paused (" + svc.mode + ")")
              root.check(saved && saved.pause.key === "4242:555" && saved.pause.paused === true, "the saved pause is kept")
              root.fakeFile("discard-code", "6", function() {
                svc.discard()
                root.waitFor(function() { return !svc.busy && svc.messageKey === "service.omarchyBusy" }, 3000, "the busy lock", function() {
                  root.check(svc.mode === "paused" && svc.message === "Omarchy is busy starting or stopping a recording; try again",
                    "exit 6 asks to try again and keeps the pause")
                  root.fakeFile("discard-code", "1", function() {
                    svc.discard()
                    root.waitFor(function() { return !svc.busy && svc.messageKey === "service.recordingGone" }, 3000, "the gone answer", function() {
                      root.check(svc.mode === "paused", "exit 1 with the recording still listed keeps the pause")
                      root.fakeFile("discard-code", "", function() {
                        svc.togglePause()
                        root.waitFor(function() { return !svc.busy && svc.mode === "recording" }, 3000, "the resume", root.next)
                      })
                    })
                  })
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

    { name: "a start checks a fresh status", run: function() {
      var svc = root.service
      // A keybinding started a recording since the last poll; the pid file is
      // left alone so only the start's own read can see it.
      root.setStatusWith(["NOPID=1"], ["recording", "9191", "999", "1", "gpu-screen-recorder", "false"], function() {
        root.refusedStart("service.alreadyRecording", "a recording since the last poll", function() {
          root.toIdle(function() {
            root.setStatusWith(["OTHER=true"], ["idle"], function() {
              root.refusedStart("service.otherRecorder", "another recorder", function() {
                root.check(svc.status.otherRecorder, "the service now holds otherRecorder")
                root.fakeFile("next-recording", "none", function() {
                  // That recorder ends; nothing reads the status while idle.
                  root.setStatusWith(["NOPID=1"], ["idle"], function() {
                    root.launchedStart("a stale otherRecorder", function() {
                      root.setStatusWith(["NOPID=1", "STARTING=true"], ["idle"], function() {
                        root.refusedStart("service.omarchyStarting", "an Omarchy start in its picker", function() {
                          root.check(svc.status.starting, "the service now holds starting")
                          // The picker is cancelled; again nothing reads while idle.
                          root.setStatusWith(["NOPID=1"], ["idle"], function() {
                            svc.setOption("countdown", 3)
                            root.launchedStart("a stale starting, after a countdown", function() {
                              svc.setOption("countdown", 0)
                              root.fakeFile("status-fail", "1", function() {
                                root.refusedStart("service.statusFailed", "an unreadable status", function() {
                                  root.fakeFile("status-fail", "", function() { root.toIdle(root.next) })
                                })
                              })
                            })
                          })
                        })
                      })
                    })
                  })
                })
              })
            })
          })
        })
      })
    } },

    { name: "stop during the start's checks", run: function() {
      var svc = root.service
      var starts = root.countCalls("capture")
      svc.notice("", [], false)
      root.fakeFile("status-delay", "1.5", function() {
        root.check(svc.start(false) === true && svc.busy, "the start waits for a slow status read")
        root.check(svc.stop() === true && !svc.busy, "stop cancels it at once")
        root.sleep(2500, function() {
          root.check(root.countCalls("capture") === starts, "the read's late answer launches nothing")
          root.check(svc.messageKey === "", "and says nothing (" + svc.message + ")")
          root.fakeFile("status-delay", "", root.next)
        })
      })
    } },

    { name: "a status read that hangs", run: function() {
      var svc = root.service
      var starts = root.countCalls("capture")
      root.fakeFile("status-delay", "9", function() {
        var began = Date.now()
        root.check(svc.start(false) === true, "the start waits")
        root.waitFor(function() { return !svc.busy && svc.messageKey === "service.statusFailed" }, 8000, "the timeout", function() {
          var waited = Date.now() - began
          root.check(waited >= 4500 && waited < 5900, "the start is dropped when the read times out (" + waited + " ms)")
          root.fakeFile("status-delay", "", function() {
            // The hung read is gone: a new one answers at once.
            root.setStatusWith(["NOPID=1", "STARTING=true"], ["idle"], function() {
              svc.refresh()
              root.waitFor(function() { return svc.status.starting }, 1500, "a new read right after the timeout", function() {
                root.check(true, "the hung read was killed")
                root.sleep(4000, function() {
                  root.check(root.countCalls("capture") === starts, "nothing launches later")
                  root.toIdle(root.next)
                })
              })
            })
          })
        })
      })
    } },

    { name: "start", run: function() {
      var svc = root.service
      root.check(svc.setOption("microphone", true) && svc.setOption("webcam", true) && !svc.setOption("countdown", 4)
        && !svc.setOption("volume", 1) && !svc.setOption("webcam", "yes"), "options are checked")
      // The camera went away since the service last checked: the start's
      // own check must see it.
      root.fakeFile("webcam", "", function() {
        root.check(svc.hasWebcam, "the service still believes in the webcam")
        root.startBody()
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
          root.next()
        })
      })
    } },

    { name: "a recording that overtakes the countdown", run: function() {
      var svc = root.service
      var starts = root.countCalls("capture")
      root.check(svc.start(false) === true && svc.mode === "countdown", "the countdown runs")
      root.setStatus(["recording", "7171", "999", "1", "gpu-screen-recorder", "false"], function() {
        root.waitFor(function() { return svc.countdownLeft === 0 && svc.messageKey === "service.alreadyRecording" }, 5000,
          "the end of the countdown", function() {
            root.sleep(500, function() {
              root.check(root.countCalls("capture") === starts, "nothing was launched over the recording")
              root.check(svc.mode === "recording" && svc.recordingKey === "7171:999", "the recording is followed")
              svc.stop()
              root.waitFor(function() { return svc.mode === "idle" && !svc.busy }, 5000, "the stop", root.next)
            })
          })
      })
    } },

    { name: "a countdown that runs out", run: function() {
      var svc = root.service
      root.writeFile("next-recording", "6161 888")
      root.waitFor(function() { return !tool.running }, 2000, "the write", function() {
        var began = Date.now()
        root.check(!svc.hasWebcam, "the service has not seen the webcam come back")
        root.ipc("start")
        root.check(svc.mode === "countdown", "the start IPC counts down too")
        root.waitFor(function() { return svc.mode === "recording" }, 6000, "the delayed start", function() {
          root.check(Date.now() - began >= 2800, "the start waited the countdown (" + (Date.now() - began) + " ms)")
          root.check(root.hasCall("capture --with-desktop-audio --with-microphone-audio --with-webcam") && svc.hasWebcam,
            "a region start ran, with the webcam its check found again")
          root.next()
        })
      })
    } },

    { name: "a stop that loses to a start", run: function() {
      var svc = root.service
      root.fakeFile("stop-loses", "1", function() {
        root.check(svc.stop() === true && svc.busy, "stop is sent")
        root.waitFor(function() { return svc.recordingKey === "6262:1" && !svc.busy }, 5000, "the new recording to free the service",
          function() {
            root.check(svc.mode === "recording", "the recording that won is followed, and the service is not left busy")
            root.fakeFile("stop-loses", "", root.next)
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
          root.check(root.countCalls("ctl pause 6262 1") === 2, "pause while paused does nothing")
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

    { name: "a countdown that ends while an action runs", run: function() {
      var svc = root.service
      var starts = root.countCalls("capture")
      svc.cycleCountdown()
      root.check(svc.options.countdown === 5, "a 5 s countdown")
      root.check(svc.start(false) === true && svc.mode === "countdown", "the countdown runs")
      root.writeFile("discard-delay", "7")
      root.waitFor(function() { return !tool.running }, 2000, "the write", function() {
        // A keybinding recording appears, and is discarded slowly.
        root.setStatus(["recording", "8181", "1", "0.1", "gpu-screen-recorder", "false"], function() {
          svc.refresh()
          root.waitFor(function() { return svc.status.recording }, 3000, "the recording", function() {
            root.check(svc.discard() === true, "discard runs")
            root.waitFor(function() { return root.hasCall("ctl discard 8181 1") }, 2000, "the discard call", function() {
              svc.refresh()
              root.waitFor(function() { return svc.countdownLeft === 0 }, 7000, "the end of the countdown", function() {
                root.check(svc.mode === "idle" && svc.busy, "idle while the discard still runs")
                root.check(svc.messageKey === "service.startDropped" && svc.messageIsError, "the dropped start is announced ("
                  + svc.message + ")")
                root.check(root.countCalls("capture") === starts, "nothing was launched")
                root.waitFor(function() { return !svc.busy }, 6000, "the discard to end", function() {
                  root.fakeFile("discard-delay", "", root.next)
                })
              })
            })
          })
        })
      })
    } },

    { name: "a launched start whose picker stays open", run: function() {
      var svc = root.service
      svc.setOption("countdown", 0)
      var starts = root.countCalls("capture")
      root.fakeFile("next-recording", "picker", function() {
        root.check(svc.start(false) === true, "the start is accepted")
        root.waitFor(function() { return root.countCalls("capture") > starts && svc.status.starting }, 5000, "Omarchy's start in its picker",
          function() {
            root.sleep(5000, function() {
              root.check(svc.busy && svc.start(false) === false, "busy while the picker stays open, and a second start is refused")
              root.check(root.countCalls("capture") === starts + 1, "nothing else was launched")
              // The picker is cancelled; the start leaves its marker behind,
              // which ctl discounts once its process is gone.
              root.exec(["sh", "-c", "echo 999999 > \"$1\"", "sh", root.runtimeDir + "/omarchy-screenrecord-starting"], function() {
                root.setStatusWith(["NOPID=1"], ["idle"], function() {
                  root.waitFor(function() { return !svc.busy }, 5000, "the service to be free despite the left-over marker", function() {
                    root.check(true, "a left-over starting marker does not keep the service busy")
                    root.exec(["rm", "-f", root.runtimeDir + "/omarchy-screenrecord-starting"], function() {
                      root.fakeFile("next-recording", "none", root.next)
                    })
                  })
                })
              })
            })
          })
      })
    } },

    { name: "a start that waits behind a slow read", run: function() {
      var svc = root.service
      var starts = root.countCalls("capture")
      svc.notice("", [], false)
      root.fakeFile("status-delay", "3.5", function() {
        // A read is under way when the start asks for its own, which runs
        // after it, past the launch grace.
        svc.refresh()
        root.check(svc.start(false) === true, "the start is accepted")
        root.sleep(2800, function() {
          root.fakeFile("status-delay", "", function() {
            root.waitFor(function() { return root.countCalls("capture") > starts || svc.messageKey !== "" }, 5000, "the launch", function() {
              root.check(root.countCalls("capture") === starts + 1 && svc.busy && svc.messageKey === "",
                "launched, and still busy while Omarchy's start runs (" + svc.message + ")")
              root.waitFor(function() { return !svc.busy }, 9000, "the start to end", root.next)
            })
          })
        })
      })
    } },

    { name: "a start as a status read ends", run: function() {
      var svc = root.service
      var starts = root.countCalls("capture")
      svc.notice("", [], false)
      root.armedAnswer = null
      root.armRead = true
      svc.refresh()
      root.waitFor(function() { return root.armedAnswer !== null }, 3000, "the armed start", function() {
        root.check(root.armedAnswer === true, "the start is accepted")
        root.waitFor(function() { return root.countCalls("capture") > starts || svc.messageKey !== "" }, 4000, "the launch", function() {
          root.check(root.countCalls("capture") === starts + 1 && svc.messageKey === "",
            "the ended read's late answer does not refuse the start (" + svc.message + ")")
          root.waitFor(function() { return !svc.busy }, 9000, "the start to end", root.next)
        })
      })
    } },

    { name: "a start as a webcam check ends", run: function() {
      var svc = root.service
      root.mark.webcamStarts = root.countCalls("capture")
      root.check(svc.setOption("webcam", true) && svc.hasWebcam, "the webcam option is on and a webcam is present")
      root.armedAnswer = null
      // A slow camera, so the start's status read answers before its own
      // webcam check does.
      root.fakeFile("webcam-delay", "1", function() {
        root.armWebcam = true
        svc.checkWebcam()
        root.waitFor(function() { return root.armedAnswer !== null }, 3000, "the armed start", root.webcamArmed)
      })
    } },

    { name: "a webcam check that hangs", run: function() {
      var svc = root.service
      var starts = root.countCalls("capture")
      root.fakeFile("webcam-delay", "9", function() {
        var began = Date.now()
        root.check(svc.start(false) === true, "the start waits for the webcam")
        root.waitFor(function() { return root.countCalls("capture") > starts }, 6000, "the launch without the webcam", function() {
          var waited = Date.now() - began
          var lines = root.callLines().filter(function(line) { return line.indexOf("capture") === 0 })
          root.check(waited >= 2700 && waited < 4500, "the check is given up after about 3 s (" + waited + " ms)")
          root.check(lines[lines.length - 1] === "capture --with-desktop-audio --with-microphone-audio" && !svc.hasWebcam,
            "the start goes on without the webcam (" + lines[lines.length - 1] + ")")
          root.waitFor(function() { return svc.messageKey === "service.webcamTimeout" }, 1000, "the notice", function() {
            root.check(svc.messageIsError && svc.message === Model.messageFallback("service.webcamTimeout"), "and says so (" + svc.message + ")")
            root.fakeFile("webcam-delay", "", function() {
              root.waitFor(function() { return !svc.busy }, 9000, "the start to end", function() {
                svc.checkWebcam()
                root.waitFor(function() { return svc.hasWebcam }, 3000, "the webcam back", root.next)
              })
            })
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
    } },

    { name: "a recording that starts while a start waits", run: function() {
      var svc = root.service
      var starts = root.countCalls("capture")
      svc.notice("", [], false)
      root.fakeFile("status-delay", "1", function() {
        root.check(svc.start(false) === true, "the start waits for its read")
        // A keybinding's recording writes Omarchy's pid file; the status the
        // read returns still shows none (as in the moment Omarchy rewrites
        // the pid file).
        root.exec(["sh", "-c", "echo 8080 > \"$1\"", "sh", root.runtimeDir + "/omarchy-screenrecord-pid"], function() {
          root.waitFor(function() { return !svc.busy && svc.messageKey !== "" }, 5000, "the start's answer", function() {
            root.check(svc.messageKey === "service.alreadyRecording" && root.countCalls("capture") === starts,
              "a pid file written since the request refuses the launch (" + svc.message + ")")
            root.fakeFile("status-delay", "", function() { root.toIdle(root.next) })
          })
        })
      })
    } },

    { name: "a discard that copies for longer than other commands may run", run: function() {
      var svc = root.service
      root.setStatus(["recording", "9393", "1", "1", "gpu-screen-recorder", "false"], function() {
        svc.refresh()
        root.waitFor(function() { return svc.status.recording }, 3000, "the recording", function() {
          // Longer than the 30 s that pause and the other commands get.
          root.fakeFile("discard-delay", "32", function() {
            root.check(svc.discard() === true && svc.discarding && svc.busy, "the discard runs, shown as discarding")
            root.sleep(31000, function() {
              root.check(svc.discarding && svc.busy && svc.messageKey === "", "still discarding after 31 s, not cut short ("
                + svc.message + ")")
              root.waitFor(function() { return !svc.discarding }, 5000, "the discard to end", function() {
                root.check(!svc.busy && svc.messageKey === "service.discarded" && !svc.messageIsError, "it ends as discarded ("
                  + svc.message + ")")
                root.fakeFile("discard-delay", "", function() { root.toIdle(root.next) })
              })
            })
          })
        })
      })
    } },

    { name: "a reload that overlaps a start", run: function() {
      var old = root.service
      old.setOption("countdown", 0)
      var edited = JSON.stringify({ options: { desktopAudio: true, microphone: false, webcam: false, countdown: 3 },
        pause: { key: "", paused: false, pausedSince: 0, pausedMs: 0 } })
      root.fakeFile("next-recording", "7070 1", function() {
        // The options are edited in the state file, then the plugin reloads:
        // the new service is built before the old one is gone.
        root.exec(["sh", "-c", "printf '%s' \"$2\" > \"$1\"", "sh", root.stateDir + "/state.json", edited], function() {
          var svc = root.newService()
          root.service = svc
          root.waitFor(function() { return svc.status.ok && svc.ipcReady && svc.stateDirReady }, 5000, "the new service", function() {
            var starts = root.countCalls("capture")
            root.check(svc.options.countdown === 3 && ServiceLink.current() === svc, "the new service is linked and reads the edited options")
            root.check(root.handlers() === 1, "one enabled IPC handler during the overlap (" + root.handlers() + ")")
            root.ipc("startFullscreen")
            root.check(svc.mode === "countdown" && old.mode === "idle",
              "IPC reaches only the new service (new " + svc.mode + ", old " + old.mode + ")")
            root.check(old.start(true) === false && !old.busy && old.mode === "idle", "the superseded service starts nothing itself")
            root.waitFor(function() { return svc.mode === "recording" }, 7000, "the counted-down start", function() {
              // The old service sees the new recording too: its pause record
              // changes, and it must not write what it holds (countdown 0).
              old.refresh()
              root.waitFor(function() { return old.status.recording }, 3000, "the old service's read", function() {
                var saved = root.savedState()
                root.check(saved && saved.options.countdown === 3 && saved.pause.key === "7070:1",
                  "the superseded service leaves the state file to the live one (" + JSON.stringify(saved) + ")")
                old.destroy()
                root.sleep(3000, function() {
                  var lines = root.callLines().filter(function(line) { return line.indexOf("capture") === 0 })
                  root.check(root.countCalls("capture") === starts + 1 && lines[lines.length - 1] === "capture --fullscreen --with-desktop-audio",
                    "exactly one start ran, nothing stopped it (" + JSON.stringify(lines.slice(starts)) + ")")
                  root.check(svc.mode === "recording" && svc.recordingKey === "7070:1", "the recording runs on")
                  svc.stop()
                  root.waitFor(function() { return svc.mode === "idle" && !svc.busy }, 5000, "the stop", root.next)
                })
              })
            })
          })
        })
      })
    } }
  ]
}
