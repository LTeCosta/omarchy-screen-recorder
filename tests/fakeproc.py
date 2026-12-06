#!/usr/bin/env python3
"""A fake /proc tree for screen-recorder-ctl tests, and a fake recorder.

Imported, it writes process entries (comm, exe, stat, cmdline, cwd) under a
directory that SCREEN_RECORDER_PROC_ROOT then points at.

Run as a script, it is a harmless recorder stand-in: it writes its own entry
under the fake root with its real pid, so screen-recorder-ctl signals it and
nothing else, and logs every SIGUSR2 and SIGINT it receives. On SIGINT it
removes its entry and exits, as a recorder that saved its file would, unless
--ignore-int is given.
"""

import argparse
import os
import shutil
import signal
import sys
import time
from pathlib import Path

EXECUTABLES = {
    "gpu-screen-recorder": "/usr/bin/gpu-screen-recorder",
    "wf-recorder": "/usr/bin/wf-recorder",
}
COMMS = {"gpu-screen-recorder": "gpu-screen-reco", "wf-recorder": "wf-recorder"}


def write_entry(proc_root, pid, comm, exe, ticks, cmdline=(), state="S", stat_comm=None, cwd=None):
    """Writes the /proc/<pid> files screen-recorder-ctl reads."""
    entry = Path(proc_root) / str(pid)
    entry.mkdir(parents=True, exist_ok=True)
    (entry / "comm").write_text(f"{comm}\n")
    if (entry / "exe").is_symlink():
        (entry / "exe").unlink()
    (entry / "exe").symlink_to(exe)
    # Fields 4 to 21 of stat, then field 22 (starttime), then a few more.
    middle = " ".join(["1", "1", "1", "0", "-1", "4194304"] + ["0"] * 12)
    (entry / "stat").write_text(
        f"{pid} ({stat_comm if stat_comm is not None else comm}) {state} {middle} {ticks} 123456 789 18446744073709551615\n"
    )
    (entry / "cmdline").write_bytes(b"".join(os.fsencode(arg) + b"\0" for arg in cmdline))
    if cwd is not None:
        if (entry / "cwd").is_symlink():
            (entry / "cwd").unlink()
        (entry / "cwd").symlink_to(cwd)
    return entry


def write_recorder(proc_root, pid, backend, ticks, args=(), **extra):
    """Writes the entry of a gpu-screen-recorder or wf-recorder process."""
    exe = EXECUTABLES[backend]
    return write_entry(proc_root, pid, COMMS[backend], exe, ticks, [exe, *args], **extra)


def write_uptime(proc_root, seconds):
    Path(proc_root).mkdir(parents=True, exist_ok=True)
    (Path(proc_root) / "uptime").write_text(f"{seconds:.2f} 1234.56\n")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--proc-root", required=True)
    parser.add_argument("--backend", choices=sorted(EXECUTABLES), required=True)
    parser.add_argument("--ticks", type=int, required=True)
    parser.add_argument("--log", required=True)
    parser.add_argument("--ready", required=True)
    parser.add_argument("--ignore-int", action="store_true")
    parser.add_argument("args", nargs=argparse.REMAINDER)
    options = parser.parse_args()
    args = options.args[1:] if options.args[:1] == ["--"] else options.args

    pid = os.getpid()
    entry = write_recorder(options.proc_root, pid, options.backend, options.ticks, args)

    def log(name):
        with open(options.log, "a", encoding="utf-8") as handle:
            handle.write(f"{name}\n")

    def on_usr2(_signum, _frame):
        log("USR2")

    def on_int(_signum, _frame):
        log("INT")
        if not options.ignore_int:
            shutil.rmtree(entry, ignore_errors=True)
            sys.exit(0)

    signal.signal(signal.SIGUSR2, on_usr2)
    signal.signal(signal.SIGINT, on_int)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    Path(options.ready).write_text(f"{pid}\n")
    # Never outlive a test run that forgot it.
    deadline = time.monotonic() + 60
    while time.monotonic() < deadline:
        time.sleep(0.05)


if __name__ == "__main__":
    main()
