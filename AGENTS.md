# Screen Recorder contributor instructions

This repository is one Omarchy shell plugin, Screen Recorder (`io.github.ltecosta.screen-recorder`), meant to be usable by anyone running Omarchy. Keep it general, self-contained and safe to run inside the shell.

## Structure

- The repository root is the plugin: `manifest.json`, the QML and JavaScript it loads (`Service.qml`, `Panel.qml`, supporting panel components, `Model.js`, `ServiceLink.js`), `screen-recorder-ctl`, `i18n/en.json`, `tests/`, `scripts/check`, `README.md`, `CHANGELOG.md` and `LICENSE`. `omarchy plugin add https://github.com/LTeCosta/omarchy-screen-recorder.git` installs a clone of it into `~/.config/omarchy/plugins/io.github.ltecosta.screen-recorder/`, and `omarchy plugin update io.github.ltecosta.screen-recorder` fast-forwards that clone to `main`.
- The plugin id is `io.github.ltecosta.screen-recorder`; it is also the IPC target.
- `scripts/check` validates the plugin and runs its tests; `.github/workflows/validation.yml` runs it on every push and pull request.

## Generality

- No machine-specific values: no host names, user names, home paths, hardware models, account names or private data in code, defaults, tests, fixtures or screenshots. Resolve paths from `HOME` or the XDG variables, and expose choices as manifest settings with sensible defaults.
- A machine's choices (whether the plugin is installed, its bar placement and settings) belong in the consuming workstation repository, not here.
- Read Omarchy's own files and talk to its services through `omarchy-shell <target> <method>`; never write files that Omarchy or another plugin owns. The plugin's own state goes in `~/.local/state/omarchy/io.github.ltecosta.screen-recorder/`, created with mode `0700`, and holds no more than it needs.

## Shell code

- Follow the Omarchy plugin rules: build on `qs.Ui` (`Panel`, `KeyboardPanel`, `BarIconButton`, `PanelHero`, `Button`, `CursorSurface`) and `qs.Commons` (`Style`, `Color`, `Translations`) so the plugin follows the theme, motion settings and language; give every animation `Style.duration(...)`.
- Treat every string from senders, files, IPC, settings and command output as untrusted: set `textFormat: Text.PlainText` on every `Text`, bound and validate parsed data, run commands as argv arrays (`Process`, `Quickshell.execDetached`), never through a shell string, and open URLs or files only after checking them.
- Keep parsing, formatting and state transitions in `Model.js` (`.pragma library`, no QML types) so `tests/model.test.js` can run it in Node; the QML binds to it.
- Keep `screen-recorder-ctl` beside the QML at the repository root, executable, syntax-checked with `bash -n` and `shellcheck`, and tested with Python `unittest` suites in `tests/` against simulated `/proc` trees (`SCREEN_RECORDER_PROC_ROOT`) and fake commands. Guard every signal and file disposal with process ownership, `<pid>` + `<start-ticks>` verification, and Omarchy recording checks (saved PID or `screenrecording-*.mp4` filename), and keep `status` reporting `otherRecorder` (excluding Omarchy-named recordings) and `starting` (confirming a live, non-zombie `omarchy-capture-screenrecording` process owned by the user) so starts refuse rather than toggling off another recorder or an Omarchy start in progress.
- Keep start refusals and post-launch tracking in `Service.qml` safe against stale idle state and hung probes: refuse starts and countdown completions at once only while a recording is running, decide `otherRecorder` and `starting` from the fresh pre-launch `status` read, bound external probes (`status` at 5 s, `omarchy-hw-webcam` at 3 s—proceeding without the webcam and showing a notice—and pending start checks at 6 s), and keep `busy` after a launch until a recording appears or a status read begun more than 3 s after launch reports `starting` false (polled every 2 s, 120 s cap).
- User-visible strings come from `i18n/en.json` through `Commons.Translations`; format numbers and clock digits through `Commons.I18n.formatNumber`. Other languages may add catalogs.
- Every monitor's bar builds its own instance of a widget. Work that must happen once per machine (polling, file watches, state writes, notifications, the IPC target) belongs in `Service.qml`, declared as the manifest's `service` entry point, which the shell creates once; widgets reach it with `bar.shell.serviceFor(moduleName)`, or under a replacement bar, whose shell offers no services, through `ServiceLink.js`. Widgets keep only per-monitor UI, render a neutral state while no service is reachable, and route panel IPC through `omarchy-shell shell summon|hide|toggle <id>` so it reaches the focused monitor.

## Validation and releases

- Run `scripts/check` before every commit.
- To try an unpublished change in the running shell, check it out in the installed clone (`git -C ~/.config/omarchy/plugins/<id> fetch <path-to-your-clone> <branch>` and `git -C ~/.config/omarchy/plugins/<id> checkout --detach FETCH_HEAD`), run `omarchy-restart-shell` (the shell keeps loaded QML until it restarts) and check `journalctl --user -o cat` for warnings that name the plugin. Once the change is on `main`, return the clone with `git -C ~/.config/omarchy/plugins/<id> checkout main` and `omarchy plugin update <id>`.
- Add regression tests for every rule in `Model.js` (including malformed and markup-shaped input) and every safety check in `screen-recorder-ctl`.
- `tests/panel.smoke.sh` verifies `Panel.qml` in a headless Quickshell against the service contract in `tests/panel-smoke/contract.txt` (checking every member against `Service.qml`) and checks every shell-kit theme and style name the plugin's QML references (`Color.*`, `Style.*`, `Border.*`, `Util.*`) against the installed kit, failing on unlisted accesses, unknown kit members, or any QML warning from the plugin. Update `tests/panel-smoke/contract.txt` whenever the service contract changes.
- Bump the manifest `version` (semantic versioning) and add a `CHANGELOG.md` entry for each user-visible change.
- Write code, comments, documentation and commit messages in US English; commit subjects are imperative sentences.
