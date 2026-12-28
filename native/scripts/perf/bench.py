#!/usr/bin/env python3
"""Compares two builds of the headless frame benchmark (`native/bench.blood`).

Runs the base and candidate `mint.bench` binaries k times each, alternating which goes first, each
run on its own fresh copy of one snapshot of the data folder. Every run is written to a JSON Lines
file as it finishes, failures included; the summary at the end compares the arms. See README.md.

    python3 scripts/perf/bench.py --base out/bench-base --candidate out/bench \\
        --data "$HOME/Library/Application Support/mint-native/data" --k 5
"""

from __future__ import annotations

import argparse
import datetime
import hashlib
import json
import os
import platform
import re
import shutil
import statistics
import subprocess
import sys
import tempfile
import time

METRIC = re.compile(
    r"^bench (?P<screen>\S+) (?P<metric>\S+_ms) median (?P<median>[-\d.]+) p95 (?P<p95>[-\d.]+)"
    r"(?: min (?P<min>[-\d.]+) max (?P<max>[-\d.]+))?(?: n (?P<n>\d+))?$"
)
STARTUP = re.compile(r"^bench startup (?P<name>\S+) (?P<ms>[-\d.]+)$")
WORK = re.compile(r"^bench (?P<screen>\S+) work (?P<what>\S+) (?P<n>\d+)$")
# Builds at or before 7d5158b print the work they timed in sentences, and no frame count.
OLD_MESSAGES = re.compile(r"^bench (?P<screen>\S+) messages (?P<n>\d+)$")
OLD_BLOCKS = re.compile(r"^bench (?P<screen>\S+) source \S+ \((?P<n>\d+) blocks\)$")
OLD_PAGES = re.compile(r"^bench (?P<screen>\S+) pages (?P<pages>\d+), page \d+, (?P<images>\d+) page images$")
OLD_KEYS = re.compile(r"^bench (?P<screen>\S+) key_frames (?P<frames>\d+) in (?P<keys>\d+) keystrokes$")

SCREENS = ("welcome", "chat", "pdf", "text")
FIXTURE_SCREENS = ("welcome", "chat")
KEY_PARTS = ("key_ms", "key_seen_frame_ms", "key_seen_host_ms", "key_shown_frame_ms", "key_shown_host_ms", "key_appkit_ms")


def required(screen: str, old_format: bool) -> tuple[list[str], list[str]]:
    """The timings (metric or startup names) and work counts screen `screen` must print.

    Mirrors `bench_required` in `bench.blood`. The old format has no frame count.
    """
    timings = [f"{screen}.draw_ms", f"{screen}.frame_ms", f"{screen}.turn_ms"]
    work = [] if old_format else [f"{screen}.frames"]
    if screen != "welcome":
        timings += [f"startup.{screen}_load_ms", f"startup.{screen}_load_io_ms"]
    if screen in ("pdf", "text"):
        timings.append(f"startup.{screen}_open_ms")
        work.append(f"{screen}.pages" if screen == "pdf" else f"{screen}.blocks")
    if screen == "pdf":
        work.append("pdf.page_images")
    if screen == "chat":
        work.append("chat.messages")
    if screen in ("chat", "pdf"):
        timings += [f"{screen}.{m}" for m in KEY_PARTS]
        work += [f"{screen}.keystrokes", f"{screen}.key_frames"]
    return timings, work


def requested_screens(screens: str | None, data: str | None) -> list[str]:
    """The screens a bench run is asked for: those named, or every screen it can run."""
    if screens:
        return [n.strip() for n in screens.split(",")]
    return [n for n in SCREENS if data is not None or n in FIXTURE_SCREENS]


def missing(parsed: dict, screens: list[str]) -> dict[str, list[str]]:
    """Per requested screen, the timings and work counts the run did not print, or counted as 0."""
    old_format = not parsed["new_work_format"]
    printed = set(parsed["metrics"]) | {f"startup.{k}" for k in parsed["startup"]}
    out: dict[str, list[str]] = {}
    for screen in screens:
        timings, work = required(screen, old_format)
        gone = [t for t in timings if t not in printed]
        gone += [f"work {w}" for w in work if parsed["work"].get(w, 0) == 0]
        if gone:
            out[screen] = gone
    return out


class LinkError(Exception):
    """A link in the data folder that cannot be copied through."""


def tree_digest(root: str) -> str:
    """One SHA-256 over every path and file's bytes under `root`, in sorted order, read through
    links as `clone_tree` and the bench copy them. Raises `LinkError` for a link that points
    nowhere or back into a folder that holds it."""
    h = hashlib.sha256()

    def walk(path: str, rel: str, within: frozenset[str]) -> None:
        real = os.path.realpath(path)
        if real in within:
            raise LinkError(f"the link {path} leads back into a folder it is in")
        within = within | {real}
        h.update(b"D\0" + rel.encode() + b"\0")
        for name in sorted(os.listdir(path)):
            child = os.path.join(path, name)
            rel_child = os.path.join(rel, name)
            if os.path.isdir(child):
                walk(child, rel_child, within)
            elif os.path.isfile(child):
                h.update(b"F\0" + rel_child.encode() + b"\0")
                with open(child, "rb") as f:
                    for block in iter(lambda: f.read(1 << 20), b""):
                        h.update(block)
            elif os.path.islink(child):
                raise LinkError(f"the link {child} points to nothing")

    walk(root, ".", frozenset())
    return h.hexdigest()


def clone_tree(src: str, dst: str) -> None:
    """Copies `src` to the new path `dst` through its links, so the copy holds what they point to
    and nothing run on it can write through a link into `src`. An APFS clone (`cp -c`) where the
    volume allows. Call `tree_digest` on `src` first: it refuses links that cannot be copied."""
    if subprocess.run(["/bin/cp", "-c", "-R", "-L", src, dst], capture_output=True).returncode == 0:
        return
    shutil.rmtree(dst, ignore_errors=True)
    shutil.copytree(src, dst, symlinks=False)


def file_sha(path: str) -> str:
    with open(path, "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()


def parse(stdout: str) -> dict:
    metrics, startup, work = {}, {}, {}
    new_format = False
    for line in stdout.splitlines():
        line = line.strip()
        if m := METRIC.match(line):
            metrics[f"{m['screen']}.{m['metric']}"] = {
                k: (float(m[k]) if k != "n" else int(m[k])) for k in ("median", "p95", "min", "max", "n") if m[k] is not None
            }
        elif m := STARTUP.match(line):
            startup[m["name"]] = float(m["ms"])
        elif m := WORK.match(line):
            work[f"{m['screen']}.{m['what']}"] = int(m["n"])
            new_format = True
        elif m := OLD_MESSAGES.match(line):
            work.setdefault(f"{m['screen']}.messages", int(m["n"]))
        elif m := OLD_BLOCKS.match(line):
            work.setdefault(f"{m['screen']}.blocks", int(m["n"]))
        elif m := OLD_PAGES.match(line):
            work.setdefault(f"{m['screen']}.pages", int(m["pages"]))
            work.setdefault(f"{m['screen']}.page_images", int(m["images"]))
        elif m := OLD_KEYS.match(line):
            work.setdefault(f"{m['screen']}.key_frames", int(m["frames"]))
            work.setdefault(f"{m['screen']}.keystrokes", int(m["keys"]))
    return {"metrics": metrics, "startup": startup, "work": work, "new_work_format": new_format}


def one_run(arm: str, binary: str, master: str | None, scratch: str, args, index: int) -> dict:
    """One bench process on a fresh copy of `master`; the copy is removed afterwards."""
    run_dir = tempfile.mkdtemp(prefix=f"{arm}-{index}-", dir=scratch)
    cmd = [os.path.abspath(binary), "--k", str(args.bench_k), "--budget-ms", str(args.budget_ms)]
    if args.screens:
        cmd += ["--screens", args.screens]
    try:
        if master is not None:
            data = os.path.join(run_dir, "data")
            clone_tree(master, data)
            cmd += ["--data", data]
        load_before = os.getloadavg()
        started = datetime.datetime.now(datetime.timezone.utc).isoformat()
        t0 = time.monotonic()
        try:
            p = subprocess.run(cmd, capture_output=True, text=True, timeout=args.timeout_s, env={**os.environ, "TMPDIR": run_dir})
            code, out, err = p.returncode, p.stdout, p.stderr
        except subprocess.TimeoutExpired as e:
            partial = e.stdout or ""
            code, out, err = None, partial.decode(errors="replace") if isinstance(partial, bytes) else partial, "timeout"
        wall = time.monotonic() - t0
        load_after = os.getloadavg()
    finally:
        shutil.rmtree(run_dir, ignore_errors=True)
    parsed = parse(out)
    gone = missing(parsed, requested_screens(args.screens, args.data))
    if code != 0:
        why = "timeout" if code is None else f"exit {code}"
    elif "bench: ok" not in out:
        why = "no \"bench: ok\" line"
    elif gone:
        why = "missing " + "; ".join(f"{screen}: {', '.join(names)}" for screen, names in gone.items())
    else:
        why = None
    rec = {
        "kind": "run",
        "arm": arm,
        "index": index,
        "binary": binary,
        "started": started,
        "wall_s": round(wall, 3),
        "exit": code,
        "ok": why is None,
        "loadavg_before": [round(x, 2) for x in load_before],
        "loadavg_after": [round(x, 2) for x in load_after],
        **parsed,
        "missing": gone,
    }
    if not rec["ok"]:
        rec["why"] = why
        rec["stdout_tail"] = out.splitlines()[-20:]
        rec["stderr_tail"] = err.splitlines()[-20:]
    return rec


def warm(binary: str) -> None:
    """Executes `binary` once, so macOS has checked its signature before the first timed run.

    `--k 0` is refused before the bench does any work. The first exec of a newly written binary
    otherwise adds about half a second to `process_to_main_ms`.
    """
    subprocess.run([os.path.abspath(binary), "--k", "0"], capture_output=True, timeout=60)


def pct(values: list[float], q: float) -> float:
    """Nearest-rank percentile."""
    s = sorted(values)
    rank = max(1, -(-len(s) * q // 100))
    return s[int(rank) - 1]


def spread(values: list[float]) -> dict:
    return {
        "median": statistics.median(values),
        "p95": pct(values, 95),
        "min": min(values),
        "max": max(values),
        "n": len(values),
    }


def summarise(runs: list[dict]) -> dict:
    """Per arm and metric: the spread of each run's median (startup lines: of their single value)."""
    out: dict = {}
    for arm in ("base", "candidate"):
        ok = [r for r in runs if r["arm"] == arm and r["ok"]]
        series: dict[str, list[float]] = {}
        for r in ok:
            for name, v in r["metrics"].items():
                series.setdefault(name, []).append(v["median"])
            for name, v in r["startup"].items():
                series.setdefault(f"startup.{name}", []).append(v)
        failed = [r for r in runs if r["arm"] == arm and not r["ok"]]
        out[arm] = {
            "runs_ok": len(ok),
            "runs_failed": len(failed),
            "failed": [{"index": r["index"], "exit": r["exit"], "why": r.get("why")} for r in failed],
            "metrics": {k: spread(v) for k, v in sorted(series.items())},
        }
    return out


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--base", required=True, help="the base mint.bench binary")
    ap.add_argument("--candidate", required=True, help="the candidate mint.bench binary")
    ap.add_argument("--data", help="data folder to snapshot once and copy for every run; never opened by a bench")
    ap.add_argument("--k", type=int, default=5, help="runs per arm (default 5)")
    ap.add_argument("--screens", help="passed to the bench as --screens")
    ap.add_argument("--bench-k", type=int, default=30, help="samples per screen inside one run (bench --k)")
    ap.add_argument("--budget-ms", type=int, default=8000, help="bench --budget-ms")
    ap.add_argument("--timeout-s", type=int, default=600, help="a run taking longer counts as failed")
    ap.add_argument("--out", default="bench-runs.jsonl", help="JSON Lines output (appended)")
    args = ap.parse_args()
    if args.k < 1:
        ap.error("--k must be at least 1")
    for b in (args.base, args.candidate):
        if not os.access(b, os.X_OK):
            ap.error(f"not an executable: {b}")

    scratch = tempfile.mkdtemp(prefix="mint-perf-bench-")
    master = None
    source_digest = None
    try:
        if args.data:
            if not os.path.isdir(args.data):
                ap.error(f"not a folder: {args.data}")
            try:
                source_digest = tree_digest(args.data)
            except LinkError as e:
                print(f"bench.py: {e}", file=sys.stderr)
                return 1
            master = os.path.join(scratch, "master")
            clone_tree(args.data, master)
            master_digest = tree_digest(master)
            if master_digest != source_digest:
                print("bench.py: the data folder changed while it was copied; quit mint and retry", file=sys.stderr)
                return 1
        header = {
            "kind": "session",
            "started": datetime.datetime.now(datetime.timezone.utc).isoformat(),
            "base": {"path": args.base, "sha256": file_sha(args.base)},
            "candidate": {"path": args.candidate, "sha256": file_sha(args.candidate)},
            "data": args.data,
            "data_digest": source_digest,
            "k": args.k,
            "bench_k": args.bench_k,
            "budget_ms": args.budget_ms,
            "screens": args.screens,
            "loadavg": [round(x, 2) for x in os.getloadavg()],
            "machine": platform.machine(),
            "macos": platform.mac_ver()[0],
        }
        for b in (args.base, args.candidate):
            warm(b)
        runs: list[dict] = []
        with open(args.out, "a") as out:
            out.write(json.dumps(header) + "\n")
            out.flush()
            for i in range(args.k):
                order = [("base", args.base), ("candidate", args.candidate)]
                if i % 2 == 1:
                    order.reverse()
                for arm, binary in order:
                    rec = one_run(arm, binary, master, scratch, args, i)
                    if master is not None:
                        rec["master_unchanged"] = tree_digest(master) == source_digest
                    runs.append(rec)
                    out.write(json.dumps(rec) + "\n")
                    out.flush()
                    state = "ok" if rec["ok"] else f"FAILED ({rec['why']})"
                    print(f"run {i + 1}/{args.k} {arm}: {state} in {rec['wall_s']:.1f} s, load {rec['loadavg_before'][0]:.2f}", file=sys.stderr)
            summary = summarise(runs)
            source_unchanged = None if args.data is None else tree_digest(args.data) == source_digest
            out.write(json.dumps({"kind": "summary", "data_unchanged": source_unchanged, **summary}) + "\n")
    finally:
        shutil.rmtree(scratch, ignore_errors=True)

    print_table(summary)
    failed = sum(summary[a]["runs_failed"] for a in summary)
    if source_unchanged is False:
        print("bench.py: the data folder changed during the session", file=sys.stderr)
        return 1
    if any(r.get("master_unchanged") is False for r in runs):
        print("bench.py: a bench changed the snapshot it was copied from", file=sys.stderr)
        return 1
    if failed:
        print(f"bench.py: {failed} run(s) failed; see {args.out}", file=sys.stderr)
        return 1
    return 0


def print_table(summary: dict) -> None:
    for arm in ("base", "candidate"):
        a = summary[arm]
        print(f"{arm}: {a['runs_ok']} run(s) ok, {a['runs_failed']} failed")
        for f in a["failed"]:
            print(f"  {arm} run {f['index'] + 1} FAILED: {f['why']}")
    base, cand = summary["base"]["metrics"], summary["candidate"]["metrics"]
    names = sorted(set(base) | set(cand))
    print(f"{'metric':<40} {'base med':>10} {'cand med':>10} {'delta':>8}   {'base min..max':>19} {'cand min..max':>19}")
    for name in names:
        b, c = base.get(name), cand.get(name)
        if b and c and b["median"]:
            delta = f"{(c['median'] - b['median']) / b['median'] * 100:+.1f}%"
        else:
            delta = "n/a"
        fmt = lambda s: f"{s['median']:10.3f}" if s else f"{'-':>10}"
        rng = lambda s: f"{s['min']:8.3f}..{s['max']:<9.3f}" if s else f"{'-':>19}"
        print(f"{name:<40} {fmt(b)} {fmt(c)} {delta:>8}   {rng(b)} {rng(c)}")


if __name__ == "__main__":
    sys.exit(main())
