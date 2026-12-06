#!/usr/bin/env bash
# Smoke test of Service.qml in a headless Quickshell, built on the installed
# Omarchy shell kit. tests/smoke/shell.qml drives one service through idle
# polling, a recording that appears, the clock, pause and resume across a
# reloaded service, a recorder that cannot pause, refused discards that keep
# the pause, stop, starts checked against a fresh status, the webcam option
# without a webcam, a countdown (cancelled, overtaken by a recording, and run
# out), discard, the panel count, the openers and the IPC target.
#
# Everything runs in a temporary home and runtime directory. Fakes of
# screen-recorder-ctl (placed next to Service.qml, where the service looks for
# it), omarchy-capture-screenrecording, omarchy-notification-send,
# omarchy-shell, omarchy-hw-webcam, omarchy-capture-webcam-resize, omaview and
# setsid are first on PATH and log their argv; no recorder, the live shell or
# Hyprland is touched. Skips itself when qs or the shell kit is missing.
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
plugin=$(dirname "$here")
kit=${OMARCHY_SHELL_DIR:-/usr/share/omarchy/shell}

if ! command -v qs >/dev/null; then
  echo "service.smoke.sh: skipped: qs not installed"
  exit 0
fi
if [[ ! -d $kit/Ui || ! -d $kit/Commons ]]; then
  echo "service.smoke.sh: skipped: no Omarchy shell kit at $kit"
  exit 0
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
config="$tmp/config"
mkdir -p "$config" "$tmp/bin" "$tmp/fake" "$tmp/home" "$tmp/run"
chmod 700 "$tmp/run"
cp "$plugin/Service.qml" "$plugin/Model.js" "$plugin/ServiceLink.js" "$config/"
[[ -d $plugin/i18n ]] && cp -r "$plugin/i18n" "$config/i18n"
cp "$here/smoke/shell.qml" "$config/shell.qml"
ln -s "$kit/Commons" "$config/Commons"
ln -s "$kit/Ui" "$config/Ui"

# set-status idle | recording <pid> <start-ticks> <elapsed> <backend> <webcam>:
# the JSON the fake screen-recorder-ctl prints, and Omarchy's pid file.
# OTHER=true / STARTING=true set otherRecorder / starting; NOPID=1 leaves the
# pid file alone, so only a fresh status read sees the change.
cat > "$tmp/bin/set-status" <<'SCRIPT'
#!/usr/bin/env bash
set -e
fake=${FAKE_DIR:?}
idle="\"outputDir\": \"/videos\", \"freeBytes\": 5000000000, \"last\": \"/videos/screenrecording-old.mp4\", \"lastBytes\": 2000000"
idle+=", \"otherRecorder\": ${OTHER:-false}, \"starting\": ${STARTING:-false}"
if [[ $1 == recording ]]; then
  printf '{"recording": true, "pid": %s, "backend": "%s", "startTicks": %s, "elapsed": %s, "file": "/videos/screenrecording-new.mp4", "bytes": 3000000, "desktopAudio": true, "microphone": true, "webcam": %s, %s}\n' \
    "$2" "$5" "$3" "$4" "$6" "$idle" > "$fake/status.tmp"
  mv -f "$fake/status.tmp" "$fake/status.json"
  [[ -n ${NOPID:-} ]] || echo "$2" > "$XDG_RUNTIME_DIR/omarchy-screenrecord-pid"
else
  printf '{"recording": false, %s}\n' "$idle" > "$fake/status.tmp"
  mv -f "$fake/status.tmp" "$fake/status.json"
  [[ -n ${NOPID:-} ]] || rm -f "$XDG_RUNTIME_DIR/omarchy-screenrecord-pid"
fi
SCRIPT

# The fake screen-recorder-ctl: pause and discard answer with the exit code
# in pause-code / discard-code (0 by default); only a discard that ends the
# recording (0, or 4 when the Trash failed) leaves it idle. status fails
# while status-fail exists. status-delay and discard-delay hold seconds to
# wait first; the wait is the read builtin on a FIFO nobody writes, so the
# process the service kills is the one that holds its output.
cat > "$config/screen-recorder-ctl" <<'SCRIPT'
#!/usr/bin/env bash
fake=${FAKE_DIR:?}
printf 'ctl %s\n' "$*" >> "$fake/calls"
hold() { [[ -e $fake/$1 ]] && read -r -t "$(cat "$fake/$1")" _ <> "$fake/fifo"; }
case $1 in
status)
  hold status-delay
  [[ -e $fake/status-fail ]] && exit 1
  cat "$fake/status.json"
  ;;
pause) exit "$(cat "$fake/pause-code" 2>/dev/null || echo 0)" ;;
discard)
  code=$(cat "$fake/discard-code" 2>/dev/null || echo 0)
  [[ $code == 0 || $code == 4 ]] && set-status idle
  hold discard-delay
  [[ $code == 0 ]] && echo /videos/screenrecording-new.mp4
  exit "$code"
  ;;
esac
SCRIPT

# omarchy-capture-screenrecording: a stop ends the recording; a start begins
# one as pid <next-pid> after a short while, as the real one does once its
# recorder has written the file. next-recording "none" starts nothing (a
# cancelled picker); "picker" leaves a start under way (status `starting`).
cat > "$tmp/bin/omarchy-capture-screenrecording" <<'SCRIPT'
#!/usr/bin/env bash
fake=${FAKE_DIR:?}
printf 'capture %s\n' "$*" >> "$fake/calls"
if [[ " $* " == *" --stop-recording "* && -e $fake/stop-loses ]]; then
  # The stop lost the lock to a start, which goes on to record.
  set-status recording 6262 1 0.1 gpu-screen-recorder false
elif [[ " $* " == *" --stop-recording "* ]]; then
  set-status idle
else
  sleep 0.3
  read -r pid ticks < "$fake/next-recording"
  case $pid in
  none) ;;
  picker) STARTING=true NOPID=1 set-status idle ;;
  *) set-status recording "$pid" "$ticks" 0.3 gpu-screen-recorder false ;;
  esac
fi
SCRIPT

for name in omarchy-notification-send omarchy-shell omarchy-capture-webcam-resize omaview setsid; do
  # shellcheck disable=SC2016 # the fake expands $* when it runs, not here
  printf '#!/usr/bin/env bash\nprintf "%%s %%s\\n" %q "$*" >> "${FAKE_DIR:?}/calls"\n' "$name" > "$tmp/bin/$name"
done
# omarchy-hw-webcam: present while the file webcam exists; webcam-delay holds
# seconds to hang first (the read builtin, so the killed process is this one).
cat > "$tmp/bin/omarchy-hw-webcam" <<'SCRIPT'
#!/usr/bin/env bash
fake=${FAKE_DIR:?}
printf 'omarchy-hw-webcam\n' >> "$fake/calls"
[[ -e $fake/webcam-delay ]] && read -r -t "$(cat "$fake/webcam-delay")" _ <> "$fake/fifo"
[[ -e $fake/webcam ]]
SCRIPT
chmod 755 "$tmp/bin"/* "$config/screen-recorder-ctl"
: > "$tmp/fake/calls"
touch "$tmp/fake/webcam"
mkfifo "$tmp/fake/fifo"
PATH="$tmp/bin:$PATH" FAKE_DIR="$tmp/fake" XDG_RUNTIME_DIR="$tmp/run" "$tmp/bin/set-status" idle || exit 1

output=$(cd "$tmp" && env -u HYPRLAND_INSTANCE_SIGNATURE -u WAYLAND_DISPLAY -u DISPLAY -u QT_QPA_PLATFORMTHEME -u QT_IM_MODULE \
  -u PIPEWIRE_REMOTE -u PIPEWIRE_RUNTIME_DIR -u PULSE_SERVER -u DBUS_SESSION_BUS_ADDRESS \
  HOME="$tmp/home" XDG_RUNTIME_DIR="$tmp/run" XDG_STATE_HOME="$tmp/home/.local/state" XDG_CONFIG_HOME="$tmp/home/.config" \
  XDG_CACHE_HOME="$tmp/home/.cache" XDG_DATA_HOME="$tmp/home/.local/share" \
  PATH="$tmp/bin:$PATH" FAKE_DIR="$tmp/fake" SMOKE_BIN="$tmp/bin" \
  QT_QPA_PLATFORM=offscreen NO_COLOR=1 \
  timeout 150 qs -p "$config/shell.qml" 2>&1)
status=$?

results=$(printf '%s\n' "$output" | sed 's/\x1b\[[0-9;]*m//g' | grep -o 'SMOKE .*' | sed 's/^SMOKE //')
printf '%s\n' "$results" | grep -v '^done ' | sed 's/^/service.smoke.sh: /'
done_line=$(printf '%s\n' "$results" | grep '^done ' | tail -n 1)
checks=$(printf '%s\n' "$results" | grep -c '^ok')
if [[ $done_line != "done 0" ]] || printf '%s\n' "$results" | grep -q '^not ok'; then
  echo "service.smoke.sh: FAILED (qs exit $status${done_line:+, $done_line})" >&2
  [[ -z $done_line ]] && printf '%s\n' "$output" | tail -n 40 >&2
  exit 1
fi
# The plugin's own QML must run without warnings.
warnings=$(printf '%s\n' "$output" | sed 's/\x1b\[[0-9;]*m//g' | grep -E 'WARN|ERROR' | grep -E '@Service\.qml\[' || true)
if [[ -n $warnings ]]; then
  printf '%s\n' "$warnings" | sed 's/^/service.smoke.sh: /' >&2
  echo "service.smoke.sh: FAILED (warnings from the plugin's QML)" >&2
  exit 1
fi
echo "service.smoke.sh: passed ($checks checks)"
