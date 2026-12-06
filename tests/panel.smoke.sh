#!/usr/bin/env bash
# Smoke test of Panel.qml in a headless Quickshell, built on the installed
# Omarchy shell kit with a stand-in KeyboardPanel and a stand-in bar, and
# bound to a stub service that exposes exactly the service contract
# (panel-smoke/contract.txt). It checks that every mode builds and offers its
# actions, that each panel action reaches the right service function, that
# markup-shaped names render as plain text, and that the plugin's QML logs no
# warnings.
#
# The contract is checked against Service.qml first, and the run is repeated
# on a copy of Panel.qml with one member misspelled, which must fail: that is
# what keeps a renamed or mistyped `service.X` from passing unnoticed.
#
# Everything runs in a temporary home and runtime directory; the live shell
# and the real service are never touched. Skips itself when qs or the shell
# kit is missing.
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
plugin=$(dirname "$here")
kit=${OMARCHY_SHELL_DIR:-/usr/share/omarchy/shell}

if ! command -v qs >/dev/null; then
  echo "panel.smoke.sh: skipped: qs not installed"
  exit 0
fi
if [[ ! -d $kit/Ui || ! -d $kit/Commons ]]; then
  echo "panel.smoke.sh: skipped: no Omarchy shell kit at $kit"
  exit 0
fi

# Each contract member must exist in Service.qml as a property or function.
contract=()
missing=0
while read -r kind name; do
  [[ -z $kind || $kind == \#* ]] && continue
  if [[ $kind == property ]]; then
    pattern="^[[:space:]]*(readonly[[:space:]]+)?property[[:space:]]+[A-Za-z]+[[:space:]]+${name}([[:space:]:]|$)"
  else
    pattern="^[[:space:]]*function[[:space:]]+${name}[[:space:]]*\\("
  fi
  if ! grep -Eq "$pattern" "$plugin/Service.qml"; then
    echo "panel.smoke.sh: Service.qml has no $kind $name" >&2
    missing=1
  fi
  contract+=("$kind:$name")
done < "$here/panel-smoke/contract.txt"
if (( missing )); then
  echo "panel.smoke.sh: FAILED (contract.txt and Service.qml disagree)" >&2
  exit 1
fi
contract_env=$(IFS=,; echo "${contract[*]}")

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# A Quickshell config holding the plugin's files, the shell kit with the
# stand-in KeyboardPanel, and the driver.
make_config() {
  local config=$1
  mkdir -p "$config/Ui"
  cp "$plugin"/*.qml "$plugin"/*.js "$config/"
  rm -f "$config/Service.qml"
  cp -r "$plugin/i18n" "$config/"
  cp "$here/panel-smoke/shell.qml" "$config/shell.qml"
  ln -s "$kit/Commons" "$config/Commons"
  local file
  for file in "$kit"/Ui/*; do
    [[ ${file##*/} == KeyboardPanel.qml ]] || ln -s "$file" "$config/Ui/"
  done
  cp "$here/panel-smoke/KeyboardPanel.qml" "$config/Ui/KeyboardPanel.qml"
}

# run <config>: prints the run's log; returns qs's exit status.
run() {
  local home="$tmp/home" runtime="$tmp/run"
  mkdir -p "$home" "$runtime"
  chmod 700 "$runtime"
  (cd "$tmp" && env -u HYPRLAND_INSTANCE_SIGNATURE -u WAYLAND_DISPLAY -u DISPLAY -u QT_QPA_PLATFORMTHEME -u QT_IM_MODULE \
    HOME="$home" XDG_RUNTIME_DIR="$runtime" XDG_STATE_HOME="$home/.local/state" XDG_CONFIG_HOME="$home/.config" \
    XDG_CACHE_HOME="$home/.cache" XDG_DATA_HOME="$home/.local/share" SMOKE_CONTRACT="$contract_env" \
    QT_QPA_PLATFORM=offscreen NO_COLOR=1 \
    timeout 90 qs -p "$1/shell.qml" 2>&1)
}

# The warnings the plugin's own QML logged. The theme's colours do not
# resolve in the headless run (the live shell assigns them), so those are not
# counted.
plugin_warnings() {
  local files qml
  files=""
  for qml in "$plugin"/*.qml; do
    qml=${qml##*/}
    files+=${files:+|}${qml%.qml}
  done
  sed 's/\x1b\[[0-9;]*m//g' | grep -E 'WARN|ERROR' | grep -E "@($files)\.qml\[" \
    | grep -v 'Unable to assign \[undefined\] to QColor' || true
}

make_config "$tmp/config"
output=$(run "$tmp/config")
status=$?
results=$(printf '%s\n' "$output" | sed 's/\x1b\[[0-9;]*m//g' | grep -o 'SMOKE .*' | sed 's/^SMOKE //')
printf '%s\n' "$results" | grep -v '^done ' | sed 's/^/panel.smoke.sh: /'
done_line=$(printf '%s\n' "$results" | grep '^done ' | tail -n 1)
checks=$(printf '%s\n' "$results" | grep -c '^ok')
if [[ $done_line != "done 0" ]] || printf '%s\n' "$results" | grep -q '^not ok'; then
  echo "panel.smoke.sh: FAILED (qs exit $status${done_line:+, $done_line})" >&2
  [[ -z $done_line ]] && printf '%s\n' "$output" | tail -n 40 >&2
  exit 1
fi
warnings=$(printf '%s\n' "$output" | plugin_warnings)
if [[ -n $warnings ]]; then
  printf '%s\n' "$warnings" | sed 's/^/panel.smoke.sh: /' >&2
  echo "panel.smoke.sh: FAILED (warnings from the plugin's QML)" >&2
  exit 1
fi

# The same run with one property and one function misspelled must fail.
make_config "$tmp/mutant"
sed -i -e 's/service\.hasWebcam\b/service.hasWebcamm/' -e 's/service\.togglePause()/service.togglePauze()/' "$tmp/mutant/Panel.qml"
if cmp -s "$plugin/Panel.qml" "$tmp/mutant/Panel.qml"; then
  echo "panel.smoke.sh: FAILED (the misspelling check found nothing to misspell in Panel.qml)" >&2
  exit 1
fi
mutant=$(run "$tmp/mutant")
mutant_results=$(printf '%s\n' "$mutant" | sed 's/\x1b\[[0-9;]*m//g' | grep -o 'SMOKE .*' | sed 's/^SMOKE //')
if ! printf '%s\n' "$mutant_results" | grep -q 'hasWebcamm' || ! printf '%s\n' "$mutant_results" | grep -q 'togglePauze' \
  || printf '%s\n' "$mutant_results" | grep -qx 'done 0'; then
  echo "panel.smoke.sh: FAILED (a misspelled service member in Panel.qml went unnoticed)" >&2
  printf '%s\n' "$mutant_results" | grep -v '^ok' | head -n 20 >&2
  exit 1
fi
echo "panel.smoke.sh: passed ($checks checks; a misspelled service member fails the run)"
