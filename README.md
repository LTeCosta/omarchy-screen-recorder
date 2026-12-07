# Screen Recorder

An [Omarchy](https://omarchy.org) bar widget and plugin service that follow and control the screen recording Omarchy creates through `omarchy-capture-screenrecording` (`gpu-screen-recorder`, with `wf-recorder` fallback).

- Live recording timer in the bar that excludes time spent paused, formats digits in the active language, and survives shell reloads.
- Pause and resume for `gpu-screen-recorder` (`SIGUSR2`; `wf-recorder` does not support pausing).
- Stop and save through `omarchy-capture-screenrecording --stop-recording`, which finalizes the file and shows Omarchy's saved notice.
- Discard with two-step confirmation: ends the recording without saving and moves the unfinished file to the Trash.
- Start a region or full-screen recording with saved desktop audio, microphone, webcam overlay (re-checked before each start and applied only while a camera is present), and countdown (`Off`, `3 s`, `5 s`, `10 s`) options.
- Live recording metrics (recorded time, file size, data rate per minute, free space), current filename and folder button, PipeWire microphone mute toggle for the recorded input, webcam overlay resize, and quick access to the newest saved recording while idle.

## Requirements

- Omarchy with `omarchy-capture-screenrecording` (plus `omarchy-hw-webcam`, `omarchy-capture-webcam-resize`, `omarchy-notification-send`, `omaview`, and `uwsm-app` with `xdg-open` for webcam detection and resizing, notifications, playback, and opening the recordings folder).
- `gpu-screen-recorder` for pause and resume (`wf-recorder` works for status, starting, stopping, and discarding, but cannot pause).
- `jq` (JSON output in `screen-recorder-ctl`).
- `gio` (GLib, optional: tried first by discard to move unfinished recordings to the Trash; when `gio` refuses or is unavailable, discard falls back to the freedesktop.org home trash).
- PipeWire (for toggling microphone mute while recording).

## Install

```bash
omarchy plugin add https://github.com/LTeCosta/omarchy-screen-recorder.git
omarchy plugin enable io.github.ltecosta.screen-recorder
```

Place the widget on the bar if it is not already placed (its default section is `right`), or move it to another section:

```bash
omarchy bar put io.github.ltecosta.screen-recorder
omarchy bar move io.github.ltecosta.screen-recorder --section right
```

Update the plugin with `omarchy plugin update io.github.ltecosta.screen-recorder`. To remove it, run `omarchy plugin disable io.github.ltecosta.screen-recorder` and `omarchy plugin remove io.github.ltecosta.screen-recorder`.

## Bar widget

The plugin's service (`Service.qml`) runs once for every monitor's bar. Each monitor's widget (`Panel.qml`) binds to it through `bar.shell.serviceFor()` under the built-in bar, or through `ServiceLink.js` under a replacement bar whose shell does not hand out plugin services. Until a service is reachable, the panel displays a neutral **Waiting for the service** state with controls disabled, and bar actions fall back to the service's IPC target.

| Mode | Bar appearance |
|---|---|
| Idle | Record-circle icon in the bar foreground color. Hidden completely when `showWhenIdle` is `false` (unless the panel is open). |
| Countdown | Timer icon followed by remaining seconds in the accent color. |
| Recording | Record icon followed by live clock (`M:SS`, or `H:MM:SS` from an hour on, excluding paused time, using the active language's digits) in the bar urgent color. |
| Paused | Pause icon followed by frozen clock, dimmed. |

On a horizontal bar, `BarClockButton.qml` places the optically sized glyph before the countdown seconds or clock; on a vertical bar, only the icon is shown. The tooltip describes the current state and each mouse click:

| Click | Idle | Countdown | Recording / Paused |
|---|---|---|---|
| Left | Toggle the panel | Toggle the panel | Toggle the panel |
| Middle | — | — | Pause or resume (`gpu-screen-recorder` only) |
| Right | Start a region recording | Cancel the countdown | Stop and save |

## Panel

Click the bar icon to open the keyboard panel. The hero shows the state icon, **Screen Recorder**, and a status subtitle (**READY**, **STARTING IN `<N>` S**, **RECORDING · `<audio>`**, **PAUSED**, or **WAITING FOR THE SERVICE**). Transient notices and errors appear below the hero and clear automatically after 6 s.

### Idle

- **Summary tiles**: **LAST** (size of the newest saved recording, or `—`), **FREE** (free space in the output directory), **AUDIO** (`Both`, `Desktop`, `Mic`, or `None`), and **DELAY** (`Off`, `3 s`, `5 s`, or `10 s`).
- **START OPTIONS** (saved): switches for **Desktop audio** (on by default), **Microphone**, and **Webcam** (shown when `omarchy-hw-webcam` detects a camera; re-checked right before each start when enabled, and passed to Omarchy only while a camera is present), plus the **Countdown** stepper (`Off`, `3 s`, `5 s`, `10 s`).
- **LAST RECORDING**: shows the newest saved `screenrecording-*.mp4` in the output directory (excluding `*-processed.mp4`), with buttons to play it (`omaview open`) and open the folder (`xdg-open`).
- **Footer**: **Region** and **Full screen**. Starting a recording closes the panel first so it neither covers the region picker nor appears in the recording. A start (and the end of a countdown) is refused at once only while a recording is running (starts are also ignored while another action is busy or a countdown is active, and a countdown that finishes while busy is dropped with a notice). Whether another screen recorder is running or an Omarchy start is in progress is decided by a fresh status read at launch (including at the end of a countdown)—alongside a fresh webcam check when **Webcam** is enabled—refusing with a dedicated message if a recording is already running, an Omarchy start is in progress, another screen recorder is running, or the status cannot be read. The service also captures Omarchy's PID file when a start is requested and re-reads it right before launching; if it now names a different PID, the launch is refused as already recording even when the status read returned idle. A status read that runs past 5 s is killed and treated as failed, and a start whose checks do not answer within 6 s is dropped. A webcam check that runs past 3 s is killed and treated as no camera; the recording then starts without the webcam and shows a notice. After a launch, the service polls status every 2 s and stays busy until the recording appears or a status read begun more than 3 s after the launch shows no Omarchy start under way (up to 120 s).

### Countdown

- Displays the remaining seconds in large type and a **Cancel** footer button.

### Recording and paused

- **Summary tiles**: **TIME** (urgent color while recording; excludes paused time and formats digits in the active language), **SIZE** (file size in decimal units), **PER MIN** (bytes per minute once at least 5 s have been recorded), and **FREE** (free space in the output directory).
- **FILE** (header metadata names the active backend, `gpu-screen-recorder` or `wf-recorder`): current filename and open-folder button.
- **AUDIO** (shown when the recording takes the microphone): **Microphone** switch toggling mute on the PipeWire source linked into the recorder's capture stream, falling back to the default PipeWire input (virtual default sources without `PwNode.audio` mute through `wpctl` via `UntypedInput`).
- **WEBCAM** (shown while `WebcamOverlay` is running): **Overlay size** stepper calling `omarchy-capture-webcam-resize smaller|larger` (`h`/`Left` for smaller, `l`/`Right` or `Enter`/`Space` for larger).
- **Footer**: **Pause** / **Resume** (dimmed and disabled with a tooltip under `wf-recorder`), **Stop & save**, and **Discard**. Discard asks twice: the first press turns the button into **Confirm discard** in urgent color for 4 s. While a discard runs, the service sets `discarding` (and keeps `busy` true) for up to 30 minutes so a cross-filesystem home-trash copy of a long recording can finish. If a discard is refused or Omarchy is busy, the recording and its pause state stay intact.

### Keyboard

| Key | Action |
|---|---|
| `j` / `k`, `Down` / `Up` | Move the cursor between rows and footer buttons |
| `h` / `l`, `Left` / `Right` | Turn a focused switch off (`h`) or on (`l`); step **Countdown** or resize **Overlay size** |
| `Enter` / `Space` | Activate the focused row or button (toggles a switch, cycles **Countdown**, enlarges **Overlay size**, plays the last recording or opens its folder, or presses a footer button) |
| `Tab` / `Shift+Tab` | Switch to the next or previous bar panel |
| `Escape` | Close the panel |
| `r` / `f` / `o` (idle) | Record a **Region** / **Full screen** / play the last recording (or open the folder when none exists) |
| `p` / `s` / `d` / `o` / `m` (recording) | **Pause** or **Resume** / **Stop & save** / **Discard** (and confirm) / open the recordings folder / mute or unmute the microphone (when recording microphone audio) |
| `c` (countdown) | **Cancel** the countdown |

## Settings

Configure bar widget settings with `omarchy bar set` or in `~/.config/omarchy/shell.json`:

| Key | Type | Default | Description |
|---|---|---|---|
| `showWhenIdle` | boolean | `true` | Keep the bar icon visible while idle. When `false`, the widget appears only during a countdown, a recording, or while its panel is open. |

```bash
omarchy bar set io.github.ltecosta.screen-recorder showWhenIdle false --json
omarchy bar get io.github.ltecosta.screen-recorder showWhenIdle
```

The widget's `active` property is true during a countdown, a recording or a discard. A host that hides its widgets until hovered can read it to keep the widget showing meanwhile.

## IPC and key bindings

`Service.qml` registers the IPC target `io.github.ltecosta.screen-recorder` 150 ms after startup and enables it only on the live (newest registered) service instance, so during a plugin reload only the new service answers IPC, counts down, launches, runs actions, or writes `state.json`:

```bash
omarchy-shell io.github.ltecosta.screen-recorder start            # region recording (honors saved options and countdown)
omarchy-shell io.github.ltecosta.screen-recorder startFullscreen  # full-screen recording
omarchy-shell io.github.ltecosta.screen-recorder stop             # stop and save, or cancel an active countdown/start
omarchy-shell io.github.ltecosta.screen-recorder togglePause      # pause or resume (gpu-screen-recorder only)
omarchy-shell io.github.ltecosta.screen-recorder pause            # pause only when currently recording
omarchy-shell io.github.ltecosta.screen-recorder resume           # resume only when currently paused
omarchy-shell io.github.ltecosta.screen-recorder discard          # end without saving and move to the Trash
omarchy-shell io.github.ltecosta.screen-recorder cancel           # cancel an active countdown
omarchy-shell io.github.ltecosta.screen-recorder toggle           # open, close, or toggle the panel on the focused monitor
omarchy-shell io.github.ltecosta.screen-recorder refresh          # run screen-recorder-ctl status immediately
omarchy-shell io.github.ltecosta.screen-recorder state            # print a JSON summary
```

`open`, `close`, and `toggle` route through `omarchy-shell shell summon|hide|toggle io.github.ltecosta.screen-recorder` so they act on the focused monitor.

Example `state` output:

```json
{"mode":"recording","recording":true,"paused":false,"countdown":0,"seconds":125,"file":"/home/user/Videos/screenrecording-2026-12-06_13-41-02.mp4","bytes":42100000,"backend":"gpu-screen-recorder","options":{"desktopAudio":true,"microphone":false,"webcam":false,"countdown":0}}
```

Suggested key bindings in `~/.config/hypr/bindings.lua` (or `~/.config/hypr/hyprland.lua`):

```lua
o.bind("SUPER + ALT + R", "Screen recorder panel", { panel = "io.github.ltecosta.screen-recorder" })
o.bind("SUPER + SHIFT + ALT + P", "Pause or resume recording", "omarchy-shell io.github.ltecosta.screen-recorder togglePause")
```

## State and runtime files

The plugin stores its own state in:

```text
${XDG_STATE_HOME:-$HOME/.local/state}/omarchy/io.github.ltecosta.screen-recorder/state.json
```

A relative `XDG_STATE_HOME` is ignored and falls back to `$HOME/.local/state`. The state directory is created with mode `0700` (and tightened to `0700` if it already exists), and `state.json` is written atomically only by the live (newest registered) service instance. It holds the saved start options (`desktopAudio`, `microphone`, `webcam`, `countdown`) and the current recording's pause bookkeeping (`key` as `<pid>:<startTicks>`, `paused`, `pausedSince`, `pausedMs`) so a shell reload preserves both options and recorded duration. Pause bookkeeping belonging to any other recording key is dropped automatically; idle status reads keep an already-empty pause record unchanged and do not rewrite `state.json`, so external edits to the file survive until the next option or pause-state change.

Omarchy's own runtime files in `$XDG_RUNTIME_DIR` are read-only to the plugin and never written by it:

- `omarchy-screenrecord-pid`: read every 2 s with a `FileView` so idle mode spawns no processes, and re-read right before launching a start so a launch is refused if a new PID appeared since the request. `screen-recorder-ctl status` runs when this file changes, on actions, when the first panel opens, every 5 s while recording, every 2 s while recording with a panel open or while a launched start is under way, and every 1 s while stopping.
- `omarchy-screenrecord-filename`: fallback output path when the recorder's command line does not carry `-o`/`-f` and its PID matches `omarchy-screenrecord-pid`.
- `omarchy-screenrecord-starting`: read only by `screen-recorder-ctl status` (confirming the PID is a live, non-zombie `omarchy-capture-screenrecording` process owned by the user) to report `starting`, so stale markers left by a killed start are ignored.
- `omarchy-screenrecord.lock`: opened read-only with `flock` while discarding.

The recordings directory is resolved the same way as `omarchy-capture-screenrecording`: `OMARCHY_SCREENRECORD_DIR`, else `XDG_VIDEOS_DIR` parsed (not sourced) from `~/.config/user-dirs.dirs`, else `XDG_VIDEOS_DIR` from the environment, else `~/Videos`.

## Discard and `screen-recorder-ctl`

Discarding ends an active recording without saving and moves the unfinished file to the Trash—trying `gio trash` first and falling back to the freedesktop.org home trash when `gio` refuses or is unavailable—then shows a desktop notification ("Recording discarded; moved to the Trash") without naming the file. Because a cross-filesystem home-trash copy can take minutes for a long recording, `Service.qml` tracks the operation with `discarding` (keeping `busy` true) and allows it up to 30 minutes to complete. It enforces these safety limits:

- **Omarchy recording scope**: `status` and `pause` follow only recordings Omarchy made—either Omarchy's PID file (`omarchy-screenrecord-pid`) names the PID, or the recorder's output file is named `screenrecording-*.mp4`. Any other `gpu-screen-recorder` or `wf-recorder` process owned by the user (such as a replay daemon or manual run) reads as not recording, sets `otherRecorder: true` (so the service refuses to start rather than letting Omarchy's toggle stop it), and is refused by `pause` (exit `1`).
- **Process identity**: every `pause` and `discard` call takes both `<pid>` and `<start-ticks>` (field 22 of `/proc/<pid>/stat`) and checks that the process is owned by the calling user and confirmed as `gpu-screen-recorder` or `wf-recorder` via both `/proc/<pid>/comm` and `/proc/<pid>/exe`. A reused PID is never signaled.
- **Omarchy filename guard**: `discard` refuses (exit `5`) without signaling anything unless the recording's file path is known and its filename matches `screenrecording-*.mp4`.
- **Lock coordination**: if `$XDG_RUNTIME_DIR/omarchy-screenrecord.lock` exists, `discard` takes a read-only `flock` for up to 3 s and re-checks `<pid>` and `<start-ticks>` after acquiring it. If Omarchy is busy starting or stopping for more than 3 s, `discard` leaves the recording untouched and exits `6`.
- **Clean shutdown and fallback**: `discard` sends `SIGINT`, waits up to 5 s, and sends `SIGKILL` only if `<pid>` and `<start-ticks>` still match the same recorder. It then runs `omarchy-capture-screenrecording --stop-recording` only when `omarchy-screenrecord-pid` named that PID (avoiding stopping any other recorder), closes any `WebcamOverlay` owned by the user, and refreshes `omarchy.indicators`.
- **Trash handling**: only a regular file (never a symlink) is moved to the Trash. `discard` tries `gio trash` first; if that fails (for example on system internal mounts where `gio` refuses, or when `gio` is unavailable), it moves the file into the home trash (`${XDG_DATA_HOME:-$HOME/.local/share}/Trash`, ignoring a relative `XDG_DATA_HOME`) following the freedesktop.org Trash specification: creating `Trash/`, `files/`, and `info/` with mode `0700` (failing if any is a symlink or non-directory), choosing a unique name across both `files/` and `info/` (up to 1000 candidates), writing `info/<name>.trashinfo` first and exclusively with a percent-encoded absolute `Path=` and local `DeletionDate=`, and hard-linking on the same filesystem (`ln -T`) or copying with preserved mode and timestamps and verifying the byte size across filesystems before removing the original. On any failure, partial trash entries are removed, the original file stays in place, and `discard` exits `4`.

### Helper CLI

`screen-recorder-ctl` sits at the plugin root and is invoked directly by `Service.qml`:

```bash
./screen-recorder-ctl status
./screen-recorder-ctl pause <pid> <start-ticks>
./screen-recorder-ctl discard <pid> <start-ticks>
```

`status` prints one JSON object. Only recordings Omarchy made (named in `omarchy-screenrecord-pid` or writing `screenrecording-*.mp4`) report `recording: true`; other recorders owned by the user read as idle and set `otherRecorder: true` (Omarchy-named recordings never set `otherRecorder`). Both idle and recording objects always include `recording`, `outputDir`, `freeBytes`, `last`, `lastBytes`, `starting` (whether `omarchy-screenrecord-starting` names a live, non-zombie `omarchy-capture-screenrecording` process owned by the user), and `otherRecorder`. When recording, it adds `pid`, `backend`, `startTicks`, `elapsed` (seconds), `file`, `bytes`, `desktopAudio`, `microphone`, and `webcam` (with `last` excluding the active file).

| Exit code | Meaning |
|---|---|
| `0` | Success (`discard` prints the trashed file's original path, or nothing if the file was already gone) |
| `1` | No such recording (bad arguments or PID/start-ticks no longer match), or for `pause`, the recorder was not made by Omarchy |
| `2` | Usage error |
| `3` | `pause` refused because the recorder is `wf-recorder` |
| `4` | `discard` ended the recording, but neither `gio trash` nor the home-trash fallback could move its file (file stays on disk) |
| `5` | `discard` refused because the file is unknown or not named `screenrecording-*.mp4` (nothing signaled) |
| `6` | `discard` not attempted because Omarchy stayed busy starting or stopping a recording for more than 3 s (nothing signaled) |

## Development

Run `scripts/check` from the repository root to validate the manifest, JSON files, executable permissions, shell syntax (`bash -n` and `shellcheck` when installed), QML (`qmllint`), and all test suites, or run the suites individually:

```bash
scripts/check
node --test tests/*.test.js                  # Model.js and ServiceLink.js
python3 -B -m unittest discover -s tests     # screen-recorder-ctl against a simulated /proc (SCREEN_RECORDER_PROC_ROOT)
bash tests/service.smoke.sh                  # Service.qml in a headless Quickshell with fake commands
bash tests/panel.smoke.sh                    # Panel.qml against tests/panel-smoke/contract.txt and shell-kit names in a headless Quickshell
```

`tests/service.smoke.sh` and `tests/panel.smoke.sh` skip themselves cleanly when `qs` or the Omarchy shell kit is not installed.

## License

MIT
