# Changelog

## 1.0.0

- Bar widget (`Panel.qml`) showing the live recording clock (excluding paused time), countdown seconds, paused state, and idle icon, with left/middle/right click controls, vertical-bar icon-only mode, and the `showWhenIdle` setting.
- Keyboard-driven panel with per-mode views for idle (saved desktop audio, microphone, webcam, and countdown options; newest saved recording with play and open-folder actions; region and full-screen start), countdown (with cancel), and active recording (time, size, data rate, and free-space tiles; file and folder row; PipeWire microphone mute switch; webcam overlay resize stepper; pause/resume, stop & save, and two-step confirm discard).
- Plugin service (`Service.qml`) shared across monitors via `bar.shell.serviceFor()` and `ServiceLink.js`, with zero-spawn idle polling on Omarchy's PID file, atomic `0700` state persistence (`state.json`) across shell reloads, and IPC target `io.github.ltecosta.screen-recorder` (`start`, `startFullscreen`, `stop`, `togglePause`, `pause`, `resume`, `discard`, `cancel`, `open`, `close`, `toggle`, `refresh`, `state`).
- Control helper (`screen-recorder-ctl`) supporting `status`, `pause`, and `discard` for `gpu-screen-recorder` and `wf-recorder`, with PID + start-ticks identity checks, user ownership verification, Omarchy filename and lock guards, and Trash disposal through `gio trash`.
- Pure state/formatting library (`Model.js`), English string catalog (`i18n/en.json`), validation script (`scripts/check`), GitHub Actions workflow, and Node, Python, and headless Quickshell test suites.
