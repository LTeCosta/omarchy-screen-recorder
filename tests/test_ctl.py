#!/usr/bin/env python3
"""Tests for screen-recorder-ctl against a fake /proc, home and commands.

Every command the script runs that could touch the real session (pgrep,
pkill, gio, omarchy-capture-screenrecording, omarchy-shell) is a fake first
on PATH. Only processes these tests start are ever signalled: pause and
discard run against fakeproc.py recorders, whose fake /proc entries carry
their real pids.

Run: python3 -B -m unittest discover -s tests
"""

import fcntl
import json
import os
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

import fakeproc

ROOT = Path(__file__).resolve().parents[1]
CTL = ROOT / "screen-recorder-ctl"
FAKEPROC = Path(__file__).resolve().parent / "fakeproc.py"
HZ = os.sysconf("SC_CLK_TCK")
STATUS_KEYS = {
    "recording", "pid", "backend", "startTicks", "elapsed", "file", "bytes", "outputDir",
    "freeBytes", "desktopAudio", "microphone", "webcam", "last", "lastBytes", "starting", "otherRecorder",
}
IDLE_KEYS = {"recording", "outputDir", "freeBytes", "last", "lastBytes", "starting", "otherRecorder"}
OMARCHY_START = ["/bin/bash", "/usr/bin/omarchy-capture-screenrecording", "--with-desktop-audio"]

FAKE_COMMANDS = {
    "omarchy-capture-screenrecording": 'echo "omarchy-capture-screenrecording $*" >>"$FAKE_LOG"\nexit 1\n',
    "omarchy-shell": 'echo "omarchy-shell $*" >>"$FAKE_LOG"\n',
    "pgrep": 'echo "pgrep $*" >>"$FAKE_LOG"\nexit "${FAKE_PGREP_STATUS:-1}"\n',
    "pkill": 'echo "pkill $*" >>"$FAKE_LOG"\nexit 1\n',
    "gio": (
        'echo "gio $*" >>"$FAKE_LOG"\n'
        '[ -z "${FAKE_GIO_FAIL:-}" ] || exit 2\n'
        '[ "$1" = trash ] && [ "$2" = -- ] || exit 3\n'
        'mv -- "$3" "$FAKE_TRASH/"\n'
    ),
}


class CtlTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        root = Path(self.tmp.name)
        self.proc = root / "proc"
        self.home = root / "home"
        self.run_dir = root / "run"
        self.trash = root / "trash"
        self.bin = root / "bin"
        self.log = root / "commands.log"
        for path in (self.proc, self.home, self.run_dir, self.trash, self.bin):
            path.mkdir()
        self.run_dir.chmod(0o700)
        self.videos = self.home / "Videos"
        self.videos.mkdir()
        (self.home / ".config").mkdir()
        (self.home / ".config/user-dirs.dirs").write_text('XDG_VIDEOS_DIR="$HOME/Videos"\n')
        (self.run_dir / "omarchy-screenrecord.lock").touch()
        fakeproc.write_uptime(self.proc, 1000.5)
        for name, body in FAKE_COMMANDS.items():
            path = self.bin / name
            path.write_text(f"#!/bin/sh\n{body}")
            path.chmod(0o755)
        self.log.touch()
        self.env = {
            "HOME": str(self.home),
            "PATH": f"{self.bin}{os.pathsep}{os.environ.get('PATH', '/usr/bin:/bin')}",
            "XDG_RUNTIME_DIR": str(self.run_dir),
            "SCREEN_RECORDER_PROC_ROOT": str(self.proc),
            "FAKE_LOG": str(self.log),
            "FAKE_TRASH": str(self.trash),
            "LANG": "C.UTF-8",
        }
        self.children = []

    def tearDown(self):
        for child in self.children:
            if child.poll() is None:
                child.kill()
            child.wait()
        self.tmp.cleanup()

    # Helpers

    def ctl(self, *args, **env):
        return subprocess.run(
            [str(CTL), *args], env={**self.env, **env}, capture_output=True, text=True, timeout=30
        )

    def status(self, **env):
        result = self.ctl("status", **env)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, "")
        lines = result.stdout.splitlines()
        self.assertEqual(len(lines), 1, result.stdout)
        return json.loads(lines[0])

    def commands(self):
        return self.log.read_text().splitlines()

    def save_pid(self, pid):
        (self.run_dir / "omarchy-screenrecord-pid").write_text(f"{pid}\n")

    def recording_file(self, name="screenrecording-2026-12-06_10-00-00.mp4", size=4096):
        path = self.videos / name
        path.write_bytes(b"\0" * size)
        return path

    def spawn(self, backend, args, ticks=90000, ignore_int=False):
        """Starts a fake recorder; returns (process, pid, signal log)."""
        index = len(self.children)
        ready = Path(self.tmp.name) / f"ready-{index}"
        signals = Path(self.tmp.name) / f"signals-{index}"
        signals.touch()
        command = [
            sys.executable, "-B", str(FAKEPROC), "--proc-root", str(self.proc), "--backend", backend,
            "--ticks", str(ticks), "--log", str(signals), "--ready", str(ready),
        ]
        if ignore_int:
            command.append("--ignore-int")
        child = subprocess.Popen([*command, "--", *args], stdin=subprocess.DEVNULL)
        self.children.append(child)
        deadline = time.monotonic() + 10
        while not ready.exists():
            self.assertIsNone(child.poll(), "fake recorder exited early")
            self.assertLess(time.monotonic(), deadline, "fake recorder did not start")
            time.sleep(0.02)
        return child, child.pid, signals

    def gsr_args(self, path, audio="default_output"):
        args = ["-w", "DP-1", "-k", "auto", "-f", "60", "-o", str(path)]
        if audio:
            args += ["-a", audio, "-ac", "aac"]
        return args

    # Status

    def test_status_idle_reports_directory_and_newest_saved_recording(self):
        older = self.recording_file("screenrecording-2026-12-01_10-00-00.mp4", 10)
        newer = self.recording_file("screenrecording-2026-12-02_10-00-00.mp4", 20)
        processed = self.recording_file("screenrecording-2026-12-03_10-00-00-processed.mp4", 30)
        other = self.recording_file("holiday.mp4", 40)
        for offset, path in enumerate((older, newer, processed, other)):
            os.utime(path, (1_700_000_000 + offset, 1_700_000_000 + offset))
        data = self.status()
        self.assertEqual(set(data), IDLE_KEYS)
        self.assertIs(data["recording"], False)
        self.assertEqual(data["outputDir"], str(self.videos))
        self.assertEqual(data["last"], str(newer))
        self.assertEqual(data["lastBytes"], 20)
        self.assertGreater(data["freeBytes"], 0)

    def test_status_idle_without_recordings(self):
        data = self.status()
        self.assertEqual(data["last"], "")
        self.assertEqual(data["lastBytes"], 0)

    def test_status_follows_a_symlinked_recordings_directory(self):
        target = Path(self.tmp.name) / "elsewhere"
        target.mkdir()
        self.videos.rmdir()
        self.videos.symlink_to(target)
        saved = self.recording_file()
        data = self.status()
        self.assertEqual(data["last"], str(saved))

    def test_output_directory_resolution_matches_omarchy(self):
        user_dirs = self.home / ".config/user-dirs.dirs"
        self.assertEqual(self.status(OMARCHY_SCREENRECORD_DIR="/srv/rec")["outputDir"], "/srv/rec")
        user_dirs.write_text('# comment\nXDG_VIDEOS_DIR="$HOME/Movies"\n')
        self.assertEqual(self.status(XDG_VIDEOS_DIR="/env")["outputDir"], f"{self.home}/Movies")
        user_dirs.write_text("XDG_VIDEOS_DIR=${HOME}/Clips")
        self.assertEqual(self.status()["outputDir"], f"{self.home}/Clips")
        user_dirs.write_text('XDG_VIDEOS_DIR="/data/My Videos"\n')
        self.assertEqual(self.status()["outputDir"], "/data/My Videos")
        user_dirs.write_text('XDG_VIDEOS_DIR=""\n')
        self.assertEqual(self.status(XDG_VIDEOS_DIR="/env")["outputDir"], f"{self.home}/Videos")
        user_dirs.unlink()
        self.assertEqual(self.status(XDG_VIDEOS_DIR="/env")["outputDir"], "/env")
        self.assertEqual(self.status()["outputDir"], f"{self.home}/Videos")
        # Omarchy reads ~/.config, not XDG_CONFIG_HOME.
        other = Path(self.tmp.name) / "xdg-config"
        other.mkdir()
        (other / "user-dirs.dirs").write_text('XDG_VIDEOS_DIR="/other"\n')
        self.assertEqual(self.status(XDG_CONFIG_HOME=str(other))["outputDir"], f"{self.home}/Videos")

    def test_status_recording_gpu_screen_recorder(self):
        older = self.recording_file("screenrecording-2026-12-01_10-00-00.mp4", 10)
        os.utime(older, (1_700_000_000, 1_700_000_000))
        current = self.recording_file(size=12345)
        fakeproc.write_recorder(self.proc, 4242, "gpu-screen-recorder", 90000,
                                self.gsr_args(current, "default_output|default_input"))
        self.save_pid(4242)
        data = self.status(FAKE_PGREP_STATUS="0")
        self.assertEqual(set(data), STATUS_KEYS)
        self.assertIs(data["recording"], True)
        self.assertEqual(data["pid"], 4242)
        self.assertEqual(data["backend"], "gpu-screen-recorder")
        self.assertEqual(data["startTicks"], 90000)
        self.assertAlmostEqual(data["elapsed"], max(0.0, 1000.5 - 90000 / HZ), places=2)
        self.assertEqual(data["file"], str(current))
        self.assertEqual(data["bytes"], 12345)
        self.assertIs(data["desktopAudio"], True)
        self.assertIs(data["microphone"], True)
        self.assertIs(data["webcam"], True)
        self.assertEqual(data["last"], str(older), "the file being recorded is not the last saved one")
        self.assertEqual(data["lastBytes"], 10)

    def test_status_gpu_screen_recorder_audio_flags(self):
        current = self.recording_file()
        self.save_pid(4242)
        for audio, desktop, microphone in [
            ("default_output", True, False), ("default_input", False, True), (None, False, False),
        ]:
            with self.subTest(audio=audio):
                fakeproc.write_recorder(self.proc, 4242, "gpu-screen-recorder", 500, self.gsr_args(current, audio))
                data = self.status()
                self.assertEqual((data["desktopAudio"], data["microphone"]), (desktop, microphone))
                self.assertIs(data["webcam"], False)

    def test_status_recording_wf_recorder(self):
        current = self.recording_file()
        self.save_pid(777)
        for device, desktop, microphone in [
            ("alsa_output.pci-0000_00_1f.3.analog-stereo.monitor", True, False),
            ("alsa_input.usb-mic.mono-fallback", False, True),
            ("omarchy_screenrec.monitor", True, True),
            (None, False, False),
        ]:
            with self.subTest(device=device):
                args = ["-g", "10,20 300x200", "-D", "-r", "60", "-R", "48000"]
                if device:
                    args.append(f"--audio={device}")
                args += ["-f", str(current)]
                fakeproc.write_recorder(self.proc, 777, "wf-recorder", 1234, args)
                data = self.status()
                self.assertIs(data["recording"], True)
                self.assertEqual(data["backend"], "wf-recorder")
                self.assertEqual(data["file"], str(current))
                self.assertEqual((data["desktopAudio"], data["microphone"]), (desktop, microphone))

    def test_stale_pid_file_hides_other_recorders(self):
        current = self.recording_file()
        fakeproc.write_recorder(self.proc, 5555, "gpu-screen-recorder", 10, self.gsr_args(current))
        self.save_pid(4242)
        self.assertIs(self.status()["recording"], False)
        # A saved pid now used by another program is just as stale.
        fakeproc.write_entry(self.proc, 4242, "bash", "/usr/bin/bash", 20, ["bash"])
        self.assertIs(self.status()["recording"], False)
        for garbage in ("", "abc", "0", "-1", "99999999999", "4242 5555"):
            with self.subTest(garbage=garbage):
                (self.run_dir / "omarchy-screenrecord-pid").write_text(garbage)
                self.assertIs(self.status()["recording"], False)

    def test_without_pid_file_only_a_recorder_writing_an_omarchy_file_counts(self):
        current = self.recording_file()
        fakeproc.write_entry(self.proc, 100, "bash", "/usr/bin/bash", 5, ["bash"])
        # A replay daemon and a manual recording are not Omarchy's.
        fakeproc.write_recorder(self.proc, 200, "gpu-screen-recorder", 6,
                                ["-w", "screen", "-c", "mp4", "-r", "60", "-o", str(self.home / "Replays")])
        fakeproc.write_recorder(self.proc, 300, "wf-recorder", 7, ["-f", str(self.videos / "talk.mp4")])
        self.assertIs(self.status()["recording"], False)
        fakeproc.write_recorder(self.proc, 5555, "gpu-screen-recorder", 10, self.gsr_args(current))
        data = self.status()
        self.assertIs(data["recording"], True)
        self.assertEqual(data["pid"], 5555)
        self.assertEqual(data["file"], str(current))

    def replay_daemon(self, pid=200):
        fakeproc.write_recorder(self.proc, pid, "gpu-screen-recorder", 6,
                                ["-w", "screen", "-c", "mp4", "-r", "60", "-o", str(self.home / "Replays")])

    def test_other_recorder_is_reported_while_idle(self):
        data = self.status()
        self.assertIs(data["otherRecorder"], False)
        self.replay_daemon()
        data = self.status()
        self.assertEqual(set(data), IDLE_KEYS)
        self.assertEqual((data["recording"], data["otherRecorder"]), (False, True))
        # A stale saved pid hides no foreign recorder either.
        self.save_pid(4242)
        data = self.status()
        self.assertEqual((data["recording"], data["otherRecorder"]), (False, True))

    def test_other_recorder_is_reported_beside_an_omarchy_recording(self):
        current = self.recording_file()
        fakeproc.write_recorder(self.proc, 4242, "gpu-screen-recorder", 10, self.gsr_args(current))
        self.save_pid(4242)
        data = self.status()
        self.assertEqual(set(data), STATUS_KEYS)
        self.assertEqual((data["recording"], data["otherRecorder"]), (True, False))
        self.replay_daemon(pid=9000)
        data = self.status()
        self.assertEqual((data["recording"], data["pid"], data["otherRecorder"]), (True, 4242, True))
        # Without the saved pid, the Omarchy-named recorder is still the recording.
        (self.run_dir / "omarchy-screenrecord-pid").unlink()
        data = self.status()
        self.assertEqual((data["recording"], data["pid"], data["otherRecorder"]), (True, 4242, True))

    def test_an_omarchy_recording_is_never_another_recorder(self):
        current = self.recording_file()
        # A lone Omarchy-named recorder without a saved pid is the recording.
        fakeproc.write_recorder(self.proc, 5555, "gpu-screen-recorder", 10, self.gsr_args(current))
        data = self.status()
        self.assertEqual((data["recording"], data["pid"], data["otherRecorder"]), (True, 5555, False))
        # A second one, wf-recorder with a name relative to its directory.
        second = self.recording_file("screenrecording-2026-12-06_11-00-00.mp4")
        fakeproc.write_recorder(self.proc, 6666, "wf-recorder", 11, ["-f", second.name], cwd=str(self.videos))
        data = self.status()
        self.assertEqual((data["recording"], data["pid"], data["otherRecorder"]), (True, 5555, False))
        # Behind a stale saved pid they are not the recording, nor foreign.
        self.save_pid(4242)
        data = self.status()
        self.assertEqual((data["recording"], data["otherRecorder"]), (False, False))
        # Saved, the recorder is the recording; the other is still Omarchy's.
        self.save_pid(6666)
        data = self.status()
        self.assertEqual((data["recording"], data["pid"], data["otherRecorder"]), (True, 6666, False))

    def test_other_recorder_needs_a_real_recorder_of_this_user(self):
        fakeproc.write_entry(self.proc, 200, "gpu-screen-reco", "/usr/bin/gpu-screen-recorder-gtk", 6,
                             ["gpu-screen-recorder-gtk"])
        fakeproc.write_entry(self.proc, 201, "bash", "/usr/bin/bash", 6, ["bash"])
        if os.geteuid() != 0:
            (self.proc / "202").symlink_to("/")
        self.assertIs(self.status()["otherRecorder"], False)

    def write_start_marker(self, pid):
        (self.run_dir / "omarchy-screenrecord-starting").write_text(f"{pid}\n")

    def test_starting_while_omarchy_start_runs(self):
        self.assertIs(self.status()["starting"], False)
        fakeproc.write_entry(self.proc, 3100, "omarchy-capture", "/usr/bin/bash", 50, OMARCHY_START)
        self.write_start_marker(3100)
        data = self.status()
        self.assertEqual(set(data), IDLE_KEYS)
        self.assertIs(data["starting"], True)
        # Also reported beside a recording, for example an older one.
        current = self.recording_file()
        fakeproc.write_recorder(self.proc, 4242, "gpu-screen-recorder", 10, self.gsr_args(current))
        self.save_pid(4242)
        data = self.status()
        self.assertEqual((data["recording"], data["starting"]), (True, True))

    def test_starting_ignores_stale_or_foreign_markers(self):
        cases = {
            "the start is gone": ("3100", None),
            "its pid is another program now": ("3100", ["/usr/bin/vim", "notes.txt"]),
            "its pid is a zombie": ("3100", "zombie"),
            "garbage": ("abc", None),
            "empty": ("", None),
            "pid zero": ("0", None),
        }
        for name, (marker, process) in cases.items():
            with self.subTest(name):
                entry = self.proc / "3100"
                if entry.exists():
                    for child in entry.iterdir():
                        child.unlink()
                    entry.rmdir()
                if process == "zombie":
                    fakeproc.write_entry(self.proc, 3100, "omarchy-capture", "/usr/bin/bash", 50, OMARCHY_START,
                                         state="Z")
                elif process:
                    fakeproc.write_entry(self.proc, 3100, "vim", "/usr/bin/vim", 50, process)
                (self.run_dir / "omarchy-screenrecord-starting").write_text(marker)
                self.assertIs(self.status()["starting"], False)
        if os.geteuid() != 0:
            (self.proc / "3200").symlink_to("/")
            self.write_start_marker(3200)
            self.assertIs(self.status()["starting"], False)

    def test_a_saved_pid_counts_whatever_its_file_is_named(self):
        fakeproc.write_recorder(self.proc, 4242, "gpu-screen-recorder", 10, ["-w", "portal", "-o", "/srv/x.mp4"])
        self.assertIs(self.status()["recording"], False)
        self.save_pid(4242)
        data = self.status()
        self.assertIs(data["recording"], True)
        self.assertEqual(data["file"], "/srv/x.mp4")

    def test_saved_file_name_is_used_only_for_the_saved_pid(self):
        current = self.recording_file()
        (self.run_dir / "omarchy-screenrecord-filename").write_text(f"{current}\n")
        fakeproc.write_recorder(self.proc, 5555, "gpu-screen-recorder", 10, ["-w", "portal"])
        self.assertIs(self.status()["recording"], False)
        self.save_pid(5555)
        self.assertEqual(self.status()["file"], str(current))

    def test_relative_output_name_resolves_against_the_recorder_directory(self):
        current = self.recording_file()
        fakeproc.write_recorder(self.proc, 5555, "wf-recorder", 10, ["-f", current.name], cwd=str(self.videos))
        self.assertEqual(self.status()["file"], str(current))

    def test_only_real_recorder_executables_count(self):
        current = self.recording_file()
        fakeproc.write_entry(self.proc, 5555, "gpu-screen-reco", "/usr/bin/gpu-screen-recorder-gtk", 10,
                             ["gpu-screen-recorder-gtk", "-o", str(current)])
        self.assertIs(self.status()["recording"], False)
        fakeproc.write_entry(self.proc, 5555, "wf-recorder", "/home/user/bin/evil", 10, ["evil"])
        self.assertIs(self.status()["recording"], False)
        # An executable replaced by an upgrade while it runs still counts.
        fakeproc.write_entry(self.proc, 5555, "wf-recorder", "/usr/bin/wf-recorder (deleted)", 10,
                             ["wf-recorder", "-f", str(current)])
        self.assertEqual(self.status()["backend"], "wf-recorder")

    def test_processes_of_other_users_do_not_count(self):
        if os.geteuid() == 0:
            self.skipTest("root owns every directory")
        # /proc/<pid> of another user's process is owned by that user.
        (self.proc / "5555").symlink_to("/")
        self.save_pid(5555)
        self.assertIs(self.status()["recording"], False)

    def test_stat_parsing_survives_parentheses_and_spaces_in_the_name(self):
        current = self.recording_file()
        fakeproc.write_recorder(self.proc, 4242, "gpu-screen-recorder", 31337, self.gsr_args(current),
                                stat_comm="a) S 1 2 3 (b c")
        self.save_pid(4242)
        self.assertEqual(self.status()["startTicks"], 31337)

    def test_elapsed_is_never_negative(self):
        current = self.recording_file()
        fakeproc.write_recorder(self.proc, 4242, "gpu-screen-recorder", 10**9, self.gsr_args(current))
        self.save_pid(4242)
        self.assertEqual(self.status()["elapsed"], 0)

    def test_elapsed_ignores_a_decimal_comma_locale(self):
        installed = subprocess.run(["locale", "-a"], capture_output=True, text=True).stdout.split()
        names = [name for name in ("pt_BR.utf8", "de_DE.utf8", "fr_FR.utf8") if name in installed]
        if not names:
            self.skipTest("no decimal-comma locale installed")
        current = self.recording_file()
        fakeproc.write_recorder(self.proc, 4242, "gpu-screen-recorder", 25, self.gsr_args(current))
        self.save_pid(4242)
        data = self.status(LC_ALL=names[0])
        self.assertAlmostEqual(data["elapsed"], 1000.5 - 25 / HZ, places=2)

    def test_status_json_is_valid_for_awkward_names(self):
        self.videos = self.home / 'Vi"de\\os é \t'
        self.videos.mkdir()
        current = self.recording_file('screenrecording-"x\\y"☃.mp4')
        fakeproc.write_recorder(self.proc, 4242, "gpu-screen-recorder", 1, self.gsr_args(current))
        self.save_pid(4242)
        data = self.status(OMARCHY_SCREENRECORD_DIR=str(self.videos))
        self.assertEqual(data["file"], str(current))
        self.assertEqual(data["outputDir"], str(self.videos))

    def test_missing_recordings_directory(self):
        data = self.status(OMARCHY_SCREENRECORD_DIR=str(self.home / "nowhere"))
        self.assertEqual((data["freeBytes"], data["last"]), (0, ""))

    def test_usage(self):
        for args in [(), ("status", "x"), ("pause", "1"), ("discard",), ("frobnicate",)]:
            with self.subTest(args=args):
                self.assertEqual(self.ctl(*args).returncode, 2)

    # Pause

    def test_pause_signals_gpu_screen_recorder(self):
        _child, pid, signals = self.spawn("gpu-screen-recorder", self.gsr_args(self.recording_file()), ticks=4000)
        result = self.ctl("pause", str(pid), "4000")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.wait_for_line(signals, "USR2")

    def test_pause_refuses_wf_recorder(self):
        _child, pid, signals = self.spawn("wf-recorder", ["-f", str(self.recording_file())], ticks=4000)
        result = self.ctl("pause", str(pid), "4000")
        self.assertEqual(result.returncode, 3)
        self.assertIn("cannot pause", result.stderr)
        time.sleep(0.2)
        self.assertEqual(signals.read_text(), "")

    def test_pause_refuses_a_recorder_omarchy_did_not_make(self):
        _child, pid, signals = self.spawn("gpu-screen-recorder", ["-w", "screen", "-o", str(self.home / "Replays")],
                                          ticks=4000)
        result = self.ctl("pause", str(pid), "4000")
        self.assertEqual(result.returncode, 1)
        self.assertIn("Not an Omarchy recording", result.stderr)
        time.sleep(0.2)
        self.assertEqual(signals.read_text(), "")
        # The same recorder, once Omarchy saved its pid, is Omarchy's.
        self.save_pid(pid)
        self.assertEqual(self.ctl("pause", str(pid), "4000").returncode, 0)
        self.wait_for_line(signals, "USR2")

    def test_pause_refuses_a_reused_pid_and_bad_arguments(self):
        _child, pid, signals = self.spawn("gpu-screen-recorder", self.gsr_args(self.recording_file()), ticks=4000)
        for args in [(str(pid), "4001"), (str(pid), "x"), ("abc", "4000"), ("0", "4000"), (f"0{pid}", "4000")]:
            with self.subTest(args=args):
                self.assertEqual(self.ctl("pause", *args).returncode, 1)
        time.sleep(0.2)
        self.assertEqual(signals.read_text(), "")

    # Discard

    def wait_for_line(self, path, line, timeout=5):
        deadline = time.monotonic() + timeout
        while line not in path.read_text().splitlines():
            self.assertLess(time.monotonic(), deadline, f"{line} never appeared in {path.name}")
            time.sleep(0.02)

    def test_discard_ends_recording_and_trashes_its_file(self):
        current = self.recording_file()
        child, pid, signals = self.spawn("gpu-screen-recorder", self.gsr_args(current), ticks=4000)
        self.save_pid(pid)
        result = self.ctl("discard", str(pid), "4000")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, f"{current}\n")
        self.assertEqual(signals.read_text(), "INT\n")
        self.assertEqual(child.wait(timeout=5), 0)
        self.assertFalse(current.exists())
        self.assertTrue((self.trash / current.name).exists())
        commands = self.commands()
        self.assertIn("omarchy-capture-screenrecording --stop-recording", commands)
        self.assertTrue(any(c.startswith("pkill ") and c.endswith("-f WebcamOverlay") for c in commands), commands)
        self.assertIn("omarchy-shell -q omarchy.indicators refresh", commands)
        self.assertIn(f"gio trash -- {current}", commands)
        # Omarchy's runtime files are left to Omarchy.
        self.assertEqual((self.run_dir / "omarchy-screenrecord-pid").read_text(), f"{pid}\n")

    def test_discard_without_saved_pid_leaves_omarchy_stop_alone(self):
        current = self.recording_file()
        child, pid, _signals = self.spawn("wf-recorder", ["-f", str(current)], ticks=4000)
        result = self.ctl("discard", str(pid), "4000")
        self.assertEqual(result.returncode, 0, result.stderr)
        child.wait(timeout=5)
        self.assertFalse(any(c.startswith("omarchy-capture-screenrecording") for c in self.commands()))
        self.assertTrue((self.trash / current.name).exists())

    def test_discard_kills_a_recorder_that_ignores_sigint(self):
        current = self.recording_file()
        child, pid, signals = self.spawn("gpu-screen-recorder", self.gsr_args(current), ticks=4000, ignore_int=True)
        self.save_pid(pid)
        result = self.ctl("discard", str(pid), "4000")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(child.wait(timeout=5), -signal.SIGKILL)
        self.assertEqual(signals.read_text(), "INT\n")
        self.assertTrue((self.trash / current.name).exists())

    def fake_tool(self, name, body):
        """Puts a wrapper for <name> first on PATH; the real tool is in /usr/bin or /bin."""
        path = self.bin / name
        path.write_text(f"#!/bin/sh\nPATH=/usr/bin:/bin\n{body}")
        path.chmod(0o755)

    def discard_without_gio(self, current, **env):
        """Discards a recording of <current> while gio refuses to trash it."""
        child, pid, _signals = self.spawn("gpu-screen-recorder", self.gsr_args(current), ticks=4000)
        self.save_pid(pid)
        result = self.ctl("discard", str(pid), "4000", FAKE_GIO_FAIL="1", **env)
        self.assertEqual(child.wait(timeout=5), 0, "the recording ends either way")
        self.assertIn(f"gio trash -- {current}", self.commands())
        return result

    def assert_home_trashed(self, trash, original, name, content):
        self.assertFalse(original.exists())
        self.assertEqual((trash / "files" / name).read_bytes(), content)
        info = (trash / "info" / f"{name}.trashinfo").read_text()
        lines = info.splitlines()
        self.assertEqual(lines[0], "[Trash Info]")
        self.assertEqual(lines[1], "Path=" + "".join(
            chr(b) if chr(b).isascii() and (chr(b).isalnum() or chr(b) in "/._~-") else f"%{b:02X}"
            for b in os.fsencode(str(original))))
        self.assertRegex(lines[2], r"^DeletionDate=\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d$")
        self.assertEqual(len(lines), 3)
        for path in (trash, trash / "files", trash / "info"):
            self.assertEqual(path.stat().st_mode & 0o777, 0o700, path)

    def test_discard_falls_back_to_the_home_trash(self):
        current = self.recording_file(size=5000)
        content = current.read_bytes()
        result = self.discard_without_gio(current)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, f"{current}\n")
        self.assert_home_trashed(self.home / ".local/share/Trash", current, current.name, content)
        self.assertEqual(list(self.trash.iterdir()), [], "gio took nothing")

    def test_home_trash_follows_xdg_data_home_and_never_replaces_a_name(self):
        data = Path(self.tmp.name) / "data"
        trash = data / "Trash"
        (trash / "files").mkdir(parents=True, mode=0o700)
        (trash / "info").mkdir(mode=0o700)
        trash.chmod(0o700)
        current = self.recording_file()
        stem = current.name[: -len(".mp4")]
        # A trashed file whose record is gone, and a record whose file is gone:
        # each name stays taken.
        (trash / "files" / current.name).write_text("older")
        (trash / "info" / f"{stem}.2.mp4.trashinfo").write_text("[Trash Info]\nPath=/stray\n")
        content = current.read_bytes()
        result = self.discard_without_gio(current, XDG_DATA_HOME=str(data))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assert_home_trashed(trash, current, f"{stem}.3.mp4", content)
        self.assertEqual((trash / "files" / current.name).read_text(), "older")
        self.assertFalse((trash / "info" / f"{current.name}.trashinfo").exists())
        self.assertEqual((trash / "info" / f"{stem}.2.mp4.trashinfo").read_text(), "[Trash Info]\nPath=/stray\n")
        self.assertFalse((trash / "files" / f"{stem}.2.mp4").exists())
        self.assertFalse((self.home / ".local/share/Trash").exists())

    def test_home_trash_encodes_the_original_path(self):
        self.videos = self.home / "My Videos %20 \u00e9"
        self.videos.mkdir()
        current = self.recording_file("screenrecording-a#b?\u2603.mp4")
        content = current.read_bytes()
        result = self.discard_without_gio(current, OMARCHY_SCREENRECORD_DIR=str(self.videos))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assert_home_trashed(self.home / ".local/share/Trash", current, current.name, content)
        info = (self.home / ".local/share/Trash/info" / f"{current.name}.trashinfo").read_text()
        self.assertIn("/My%20Videos%20%2520%20%C3%A9/screenrecording-a%23b%3F%E2%98%83.mp4\n", info)

    def test_home_trash_copies_across_file_systems(self):
        # A hard link fails across file systems; the file is then copied.
        self.fake_tool("ln", 'echo "ln $*" >>"$FAKE_LOG"\nexit 1\n')
        current = self.recording_file(size=70000)
        content = current.read_bytes()
        result = self.discard_without_gio(current)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(any(c.startswith("ln ") for c in self.commands()))
        self.assert_home_trashed(self.home / ".local/share/Trash", current, current.name, content)

    def test_home_trash_keeps_the_original_when_the_copy_falls_short(self):
        self.fake_tool("ln", "exit 1\n")
        # A copy that stops early, as on a full disk, yet reports success.
        self.fake_tool("cp", 'for last; do :; done\nhead -c 100 "$4" >"$last"\n')
        current = self.recording_file(size=70000)
        content = current.read_bytes()
        result = self.discard_without_gio(current)
        self.assertEqual(result.returncode, 4)
        self.assertEqual(result.stdout, "")
        self.assertIn("Trash", result.stderr)
        self.assertEqual(current.read_bytes(), content)
        trash = self.home / ".local/share/Trash"
        self.assertEqual(list((trash / "files").iterdir()), [])
        self.assertEqual(list((trash / "info").iterdir()), [])

    def test_discard_reports_when_no_trash_takes_the_file(self):
        (self.home / ".local/share").mkdir(parents=True)
        (self.home / ".local/share/Trash").write_text("not a directory")
        current = self.recording_file()
        result = self.discard_without_gio(current)
        self.assertEqual(result.returncode, 4)
        self.assertEqual(result.stdout, "")
        self.assertIn("Trash", result.stderr)
        self.assertTrue(current.exists())

    def test_discard_refuses_a_file_omarchy_did_not_name(self):
        for args in (self.gsr_args(self.recording_file("thesis-defense.mp4")), ["-w", "portal"]):
            with self.subTest(args=args):
                child, pid, signals = self.spawn("gpu-screen-recorder", args, ticks=4000)
                result = self.ctl("discard", str(pid), "4000")
                self.assertEqual(result.returncode, 5)
                time.sleep(0.2)
                self.assertIsNone(child.poll())
                self.assertEqual(signals.read_text(), "")
                child.kill()
        self.assertTrue((self.videos / "thesis-defense.mp4").exists())
        self.assertEqual(self.commands(), [])

    def test_discard_refuses_a_reused_pid(self):
        current = self.recording_file()
        child, pid, signals = self.spawn("gpu-screen-recorder", self.gsr_args(current), ticks=4000)
        self.save_pid(pid)
        self.assertEqual(self.ctl("discard", str(pid), "3999").returncode, 1)
        time.sleep(0.2)
        self.assertIsNone(child.poll())
        self.assertEqual(signals.read_text(), "")
        self.assertTrue(current.exists())
        self.assertEqual(self.commands(), [])

    def test_discard_waits_out_omarchy_starting_or_stopping(self):
        current = self.recording_file()
        child, pid, signals = self.spawn("gpu-screen-recorder", self.gsr_args(current), ticks=4000)
        self.save_pid(pid)
        with open(self.run_dir / "omarchy-screenrecord.lock", "rb") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            result = self.ctl("discard", str(pid), "4000")
        self.assertEqual(result.returncode, 6)
        self.assertIn("starting or stopping", result.stderr)
        self.assertIsNone(child.poll())
        self.assertEqual(signals.read_text(), "")
        self.assertTrue(current.exists())


if __name__ == "__main__":
    unittest.main()
