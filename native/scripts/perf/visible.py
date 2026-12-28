#!/usr/bin/env python3
"""Measures visible launches of the mint app: startup, memory and idle cost.

OPENS A WINDOW ON SCREEN for each run. Runs the base and candidate `mint.main` binaries k times
each, alternating which goes first. Each run starts on its own fresh copy of the data folder (the
folder given is only read, to make the copy), with MINT_STARTUP_TRACE=1, and records:

  - every startup milestone the trace prints (`platform/startup_trace.blood`);
  - the physical footprint once the class has drawn and `--settle-s` has passed;
  - CPU % and wake-ups per second over the following `--idle-s` with no input;

then sends SIGTERM and deletes the copy. Every run is written to a JSON Lines file. See README.md.

    python3 scripts/perf/visible.py --candidate out/mint --k 1
"""

from __future__ import annotations

import argparse
import ctypes
import datetime
import json
import os
import platform
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time

# `bench.py` beside this script: Python puts the script's folder first on the import path.
from bench import LinkError, clone_tree, file_sha, spread, tree_digest

DEFAULT_DATA = os.path.expanduser("~/Library/Application Support/mint-native/data")
MILESTONE = re.compile(r"^mint startup: (?P<name>\S+) (?P<ms>[-\d.]+) ms$")
# The milestone that means the launch is done: the reopened class on screen.
READY = "first_class_frame"
# Builds from before that milestone existed stand in their first frame with booted data.
READY_FALLBACK = "first_booted_frame"


def ready_milestone(binary: str) -> str:
    """The milestone `binary` prints once its launch is done: `READY` if it knows it."""
    with open(binary, "rb") as f:
        return READY if READY.encode() in f.read() else READY_FALLBACK

_libproc = ctypes.CDLL("/usr/lib/libproc.dylib")
_libc = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
RUSAGE_INFO_V4 = 4


class _Timebase(ctypes.Structure):
    _fields_ = [("numer", ctypes.c_uint32), ("denom", ctypes.c_uint32)]


_tb = _Timebase()
_libc.mach_timebase_info(ctypes.byref(_tb))


def rusage(pid: int) -> dict | None:
    """`proc_pid_rusage` (V4) for `pid`: CPU time in ns, wake-ups, footprint in bytes."""
    buf = (ctypes.c_uint64 * 64)()
    if _libproc.proc_pid_rusage(pid, RUSAGE_INFO_V4, ctypes.byref(buf)) != 0:
        return None
    # `rusage_info_v4`: a 16-byte UUID, then 64-bit fields in order.
    f = buf[2:]
    ticks_ns = _tb.numer / _tb.denom
    return {
        "cpu_ns": (f[0] + f[1]) * ticks_ns,  # ri_user_time + ri_system_time, in mach ticks
        "idle_wakeups": f[2],  # ri_pkg_idle_wkups
        "interrupt_wakeups": f[3],  # ri_interrupt_wkups
        "footprint": f[7],  # ri_phys_footprint
        "t": time.monotonic(),
    }


def set_reopen(master: str, reopen: str) -> str | None:
    """Makes the snapshot at `master` reopen a class at start, as `lastClass` in its `ui.json`.

    `reopen` is a class id, `latest` (the class whose `class.json` was updated last) or `none` (the
    snapshot as it is). Answers the class it reopens, or None.
    """
    ui_path = os.path.join(master, "ui.json")
    ui = {}
    if os.path.exists(ui_path):
        with open(ui_path) as f:
            ui = json.load(f)
    if reopen == "none":
        return ui.get("lastClass")
    if reopen == "latest":
        classes = []
        root = os.path.join(master, "classes")
        for name in os.listdir(root) if os.path.isdir(root) else []:
            try:
                with open(os.path.join(root, name, "class.json")) as f:
                    classes.append((json.load(f).get("updatedAt", ""), name))
            except (OSError, ValueError):
                continue
        if not classes:
            raise SystemExit("visible.py: the data folder has no class to reopen; pass --reopen none")
        reopen = max(classes)[1]
    elif not os.path.isdir(os.path.join(master, "classes", reopen)):
        raise SystemExit(f"visible.py: no class {reopen} in the data folder")
    ui["lastClass"] = reopen
    with open(ui_path, "w") as f:
        json.dump(ui, f, indent=2)
    return reopen


def one_run(arm: str, binary: str, source: str, scratch: str, args, index: int) -> dict:
    run_dir = tempfile.mkdtemp(prefix=f"{arm}-{index}-", dir=scratch)
    data = os.path.join(run_dir, "data")
    clone_tree(source, data)
    env = {**os.environ, "MINT_NATIVE_DATA_DIR": data, "MINT_STARTUP_TRACE": "1", "TMPDIR": run_dir}
    milestones: dict[str, float] = {}
    other_stderr: list[str] = []
    got = threading.Condition()
    rec: dict = {"kind": "run", "arm": arm, "index": index, "binary": binary, "loadavg_before": [round(x, 2) for x in os.getloadavg()]}
    rec["started"] = datetime.datetime.now(datetime.timezone.utc).isoformat()
    ready = ready_milestone(binary)
    rec["ready_milestone"] = ready
    launched = time.monotonic()
    p = subprocess.Popen([os.path.abspath(binary)], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)

    def read_stderr() -> None:
        for line in p.stderr:
            line = line.rstrip("\n")
            if m := MILESTONE.match(line):
                with got:
                    milestones[m["name"]] = float(m["ms"])
                    got.notify_all()
            elif len(other_stderr) < 50:
                other_stderr.append(line)

    reader = threading.Thread(target=read_stderr, daemon=True)
    reader.start()
    try:
        deadline = launched + args.ready_timeout_s
        with got:
            while ready not in milestones and p.poll() is None and time.monotonic() < deadline:
                got.wait(0.1)
        if p.poll() is not None:
            rec["error"] = f"exited {p.returncode} before {ready}"
        elif ready not in milestones:
            rec["error"] = f"no {ready} within {args.ready_timeout_s} s (does the copy reopen a class?)"
        else:
            # Settle from the milestone itself, not from when it was read, so every arm and run is
            # measured the same time after its class drew. Milestones count from the process start.
            time.sleep(max(0.0, launched + milestones[ready] / 1000 + args.settle_s - time.monotonic()))
            settled = rusage(p.pid)
            time.sleep(args.idle_s)
            idle = rusage(p.pid)
            if settled is None or idle is None or p.poll() is not None:
                rec["error"] = "the process went away during the idle window"
            else:
                span = idle["t"] - settled["t"]
                rec["footprint_settled_mb"] = round(settled["footprint"] / 2**20, 2)
                rec["footprint_idle_end_mb"] = round(idle["footprint"] / 2**20, 2)
                rec["idle_window_s"] = round(span, 3)
                rec["idle_cpu_pct"] = round((idle["cpu_ns"] - settled["cpu_ns"]) / (span * 1e9) * 100, 3)
                rec["idle_wakeups_per_s"] = round((idle["idle_wakeups"] - settled["idle_wakeups"]) / span, 2)
                rec["interrupt_wakeups_per_s"] = round((idle["interrupt_wakeups"] - settled["interrupt_wakeups"]) / span, 2)
                rec["cpu_s_at_idle_end"] = round(idle["cpu_ns"] / 1e9, 3)
    finally:
        if p.poll() is None:
            p.send_signal(signal.SIGTERM)
            try:
                p.wait(timeout=10)
            except subprocess.TimeoutExpired:
                p.kill()
                p.wait()
                rec["killed"] = True
        reader.join(timeout=2)
        shutil.rmtree(run_dir, ignore_errors=True)
    rec["exit"] = p.returncode
    rec["milestones_ms"] = dict(milestones)
    rec["loadavg_after"] = [round(x, 2) for x in os.getloadavg()]
    rec["ok"] = "error" not in rec
    if not rec["ok"]:
        rec["stderr_tail"] = other_stderr[-20:]
    return rec


METRICS = ("footprint_settled_mb", "footprint_idle_end_mb", "idle_cpu_pct", "idle_wakeups_per_s", "interrupt_wakeups_per_s")


def summarise(runs: list[dict], arms: list[str]) -> dict:
    out = {}
    for arm in arms:
        ok = [r for r in runs if r["arm"] == arm and r["ok"]]
        series: dict[str, list[float]] = {}
        for r in ok:
            for name, v in r["milestones_ms"].items():
                series.setdefault(f"startup.{name}", []).append(v)
            for name in METRICS:
                series.setdefault(name, []).append(r[name])
        out[arm] = {
            "runs_ok": len(ok),
            "runs_failed": len([r for r in runs if r["arm"] == arm and not r["ok"]]),
            "metrics": {k: spread(v) for k, v in sorted(series.items())},
        }
    return out


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--candidate", required=True, help="the candidate mint.main binary")
    ap.add_argument("--base", help="the base mint.main binary; without it only the candidate runs")
    ap.add_argument("--data", default=DEFAULT_DATA, help=f"data folder to copy for every run (default: {DEFAULT_DATA})")
    ap.add_argument("--k", type=int, default=5, help="runs per arm (default 5)")
    ap.add_argument(
        "--reopen",
        default="latest",
        help="class the copy reopens at start: a class id, latest (default) or none (the folder as it is)",
    )
    ap.add_argument(
        "--warmup",
        type=int,
        default=1,
        help="unmeasured launches per arm first (default 1): the first exec of a new binary pays its signature check",
    )
    ap.add_argument("--settle-s", type=float, default=5.0, help="wait after the class is on screen (default 5)")
    ap.add_argument("--idle-s", type=float, default=10.0, help="idle window for CPU and wake-ups (default 10)")
    ap.add_argument("--ready-timeout-s", type=float, default=60.0, help="a launch not ready by then fails")
    ap.add_argument("--out", default="visible-runs.jsonl", help="JSON Lines output (appended)")
    args = ap.parse_args()
    if args.k < 1:
        ap.error("--k must be at least 1")
    if args.warmup < 0:
        ap.error("--warmup cannot be negative")
    arms = [("candidate", args.candidate)] if not args.base else [("base", args.base), ("candidate", args.candidate)]
    for _, b in arms:
        if not os.access(b, os.X_OK):
            ap.error(f"not an executable: {b}")
    if not os.path.isdir(args.data):
        ap.error(f"not a folder: {args.data}")

    scratch = tempfile.mkdtemp(prefix="mint-perf-visible-")
    try:
        try:
            before = tree_digest(args.data)
        except LinkError as e:
            print(f"visible.py: {e}", file=sys.stderr)
            return 1
        # One snapshot, so every run starts from the same files even if mint writes the original.
        master = os.path.join(scratch, "master")
        clone_tree(args.data, master)
        if tree_digest(master) != before:
            print("visible.py: the data folder changed while it was copied; quit mint and retry", file=sys.stderr)
            return 1
        reopened = set_reopen(master, args.reopen)
        snapshot = tree_digest(master)
        header = {
            "kind": "session",
            "started": datetime.datetime.now(datetime.timezone.utc).isoformat(),
            "arms": {arm: {"path": b, "sha256": file_sha(b)} for arm, b in arms},
            "data": args.data,
            "data_digest": before,
            "reopen": reopened,
            "k": args.k,
            "warmup": args.warmup,
            "settle_s": args.settle_s,
            "idle_s": args.idle_s,
            "loadavg": [round(x, 2) for x in os.getloadavg()],
            "machine": platform.machine(),
            "macos": platform.mac_ver()[0],
        }
        runs: list[dict] = []
        with open(args.out, "a") as out:
            out.write(json.dumps(header) + "\n")
            out.flush()
            for arm, binary in arms:
                for w in range(args.warmup):
                    rec = one_run(arm, binary, master, scratch, args, -1 - w)
                    rec["warmup"] = True
                    out.write(json.dumps(rec) + "\n")
                    out.flush()
                    print(f"warm-up {arm}: {'ok' if rec['ok'] else 'FAILED: ' + str(rec.get('error'))}", file=sys.stderr)
            for i in range(args.k):
                order = list(arms)
                if i % 2 == 1:
                    order.reverse()
                for arm, binary in order:
                    rec = one_run(arm, binary, master, scratch, args, i)
                    rec["master_unchanged"] = tree_digest(master) == snapshot
                    runs.append(rec)
                    out.write(json.dumps(rec) + "\n")
                    out.flush()
                    state = "ok" if rec["ok"] else f"FAILED: {rec.get('error')}"
                    print(f"run {i + 1}/{args.k} {arm}: {state}", file=sys.stderr)
            summary = summarise(runs, [a for a, _ in arms])
            data_unchanged = tree_digest(args.data) == before
            out.write(json.dumps({"kind": "summary", "data_unchanged": data_unchanged, **summary}) + "\n")
    finally:
        shutil.rmtree(scratch, ignore_errors=True)

    for arm, s in summary.items():
        print(f"{arm}: {s['runs_ok']} ok, {s['runs_failed']} failed")
        for name, v in s["metrics"].items():
            print(f"  {name:<36} median {v['median']:10.3f}  min {v['min']:10.3f}  max {v['max']:10.3f}  n {v['n']}")
    if not data_unchanged:
        # Expected if mint itself ran on the folder meanwhile; the runs used the snapshot.
        print("visible.py: note: the data folder changed during the session (the runs used a snapshot)", file=sys.stderr)
    if any(not r["master_unchanged"] for r in runs):
        print("visible.py: a run changed the snapshot it was copied from", file=sys.stderr)
        return 1
    failed = sum(s["runs_failed"] for s in summary.values())
    if failed:
        print(f"visible.py: {failed} run(s) failed; see {args.out}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
