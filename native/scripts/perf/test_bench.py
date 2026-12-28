#!/usr/bin/env python3
"""Self-test for bench.py: runs it against stub benches whose output is fixed, and checks which
runs it fails and what its summary says. Needs no build and opens no window.

    python3 scripts/perf/test_bench.py
"""

from __future__ import annotations

import json
import os
import stat
import subprocess
import sys
import tempfile
import unittest

BENCH_PY = os.environ.get("BENCH_PY", os.path.join(os.path.dirname(os.path.abspath(__file__)), "bench.py"))


def timings(screen: str) -> list[str]:
    lines = [f"bench {screen} {m} median 1.0 p95 1.5 min 0.9 max 1.6 n 28" for m in ("draw_ms", "frame_ms", "turn_ms")]
    if screen in ("chat", "pdf"):
        for m in ("key_ms", "key_seen_frame_ms", "key_seen_host_ms", "key_shown_frame_ms", "key_shown_host_ms", "key_appkit_ms"):
            lines.append(f"bench {screen} {m} median 2.0 p95 2.5 min 1.9 max 2.6 n 28")
    if screen != "welcome":
        lines += [f"bench startup {screen}_load_ms 40.0", f"bench startup {screen}_load_io_ms 9.0"]
    if screen in ("pdf", "text"):
        lines.append(f"bench startup {screen}_open_ms 30.0")
    return lines


# What mint.bench prints per screen since 4fa9463: timings and `work` counts.
NEW = {
    "welcome": timings("welcome") + ["bench welcome work frames 30"],
    "chat": timings("chat")
    + ["bench chat work frames 60", "bench chat work messages 16", "bench chat work keystrokes 30", "bench chat work key_frames 60"],
    "pdf": timings("pdf")
    + [
        "bench pdf work frames 60",
        "bench pdf work pages 12",
        "bench pdf work page_images 4",
        "bench pdf work keystrokes 30",
        "bench pdf work key_frames 60",
    ],
    "text": timings("text") + ["bench text work frames 30", "bench text work blocks 1500"],
}

# What builds at or before 7d5158b print: the same timings, the work in sentences, no frame count.
OLD = {
    "welcome": timings("welcome"),
    "chat": timings("chat") + ["bench chat messages 16", "bench chat key_frames 60 in 30 keystrokes"],
    "pdf": timings("pdf")
    + ["bench pdf source s1 (0 blocks)", "bench pdf pages 12, page 1, 4 page images", "bench pdf key_frames 60 in 30 keystrokes"],
    "text": timings("text") + ["bench text source s2 (1500 blocks)"],
}

STUB = """#!{python}
import sys
argv = sys.argv[1:]
if argv[:2] == ["--k", "0"]:
    print("bench: --k and --budget-ms take a number above 0")
    sys.exit(2)
screens = None
data = "--data" in argv
if "--screens" in argv:
    screens = argv[argv.index("--screens") + 1].split(",")
else:
    screens = ["welcome", "chat"] + (["pdf", "text"] if data else [])
out = {out!r}
if {check_data!r} and data:
    import os
    classes = os.path.join(argv[argv.index("--data") + 1], "classes")
    # What the bench would copy through: a link here would lead back to the original folder.
    if os.path.islink(classes) or not os.path.isfile(os.path.join(classes, "c", "class.json")):
        print("bench: failed at text: classes is not a copy")
        sys.exit(1)
    with open(os.path.join(classes, "c", "class.json"), "a") as f:
        f.write("written by the bench")
print("bench startup process_to_main_ms 4.0")
print("bench startup math_face_ms 0.3")
for s in screens:
    if s in {skip!r}:
        print("bench " + s + " skipped (needs --data)")
        continue
    for line in out[s]:
        if line not in {drop!r}:
            print(line)
if {ok!r}:
    print("bench: ok")
sys.exit({code})
"""


def stub(folder: str, name: str, out: dict, *, skip=(), drop=(), ok=True, code=0, check_data=False) -> str:
    path = os.path.join(folder, name)
    with open(path, "w") as f:
        f.write(STUB.format(python=sys.executable, out=out, skip=list(skip), drop=list(drop), ok=ok, code=code, check_data=check_data))
    os.chmod(path, os.stat(path).st_mode | stat.S_IXUSR)
    return path


class BenchPyTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory(prefix="mint-bench-py-test-")
        self.dir = self.tmp.name
        self.full = stub(self.dir, "full", NEW)

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def run_bench(self, candidate: str, *extra: str, base: str | None = None) -> tuple[int, list[dict], str]:
        out = os.path.join(self.dir, "runs.jsonl")
        if os.path.exists(out):
            os.remove(out)
        cmd = [sys.executable, BENCH_PY, "--base", base or self.full, "--candidate", candidate, "--k", "2", "--out", out, *extra]
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=120)
        with open(out) as f:
            lines = [json.loads(line) for line in f]
        return p.returncode, lines, p.stdout + p.stderr

    def candidate_runs(self, lines: list[dict]) -> list[dict]:
        return [r for r in lines if r["kind"] == "run" and r["arm"] == "candidate"]

    def assert_fails(self, candidate: str, why: str, *extra: str) -> None:
        code, lines, printed = self.run_bench(candidate, *extra)
        self.assertEqual(code, 1, printed)
        runs = self.candidate_runs(lines)
        self.assertEqual(len(runs), 2)
        for r in runs:
            self.assertFalse(r["ok"], r)
            self.assertIn(why, r["why"])
        # The base arm, with every result, passes in the same session.
        self.assertTrue(all(r["ok"] for r in lines if r["kind"] == "run" and r["arm"] == "base"))
        # The summary, in the file and on screen, names each failed run and why.
        summary = lines[-1]
        self.assertEqual(summary["kind"], "summary")
        self.assertEqual(summary["candidate"]["runs_failed"], 2)
        self.assertEqual(summary["candidate"]["runs_ok"], 0)
        self.assertEqual([f["index"] for f in summary["candidate"]["failed"]], [0, 1])
        self.assertIn("candidate: 0 run(s) ok, 2 failed", printed)
        self.assertIn(f"candidate run 1 FAILED: {runs[0]['why']}", printed)
        self.assertIn(f"candidate run 2 FAILED: {runs[1]['why']}", printed)

    def test_complete_runs_pass(self) -> None:
        code, lines, printed = self.run_bench(self.full)
        self.assertEqual(code, 0, printed)
        runs = [r for r in lines if r["kind"] == "run"]
        self.assertEqual(len(runs), 4)
        self.assertTrue(all(r["ok"] and r["missing"] == {} for r in runs), runs)
        self.assertIn("candidate: 2 run(s) ok, 0 failed", printed)

    def test_complete_runs_with_data_pass(self) -> None:
        data = os.path.join(self.dir, "data")
        os.mkdir(data)
        code, _, printed = self.run_bench(self.full, "--data", data)
        self.assertEqual(code, 0, printed)

    def test_old_format_runs_pass(self) -> None:
        old = stub(self.dir, "old", OLD)
        data = os.path.join(self.dir, "data")
        os.mkdir(data)
        code, lines, printed = self.run_bench(old, "--data", data, base=old)
        self.assertEqual(code, 0, printed)
        runs = [r for r in lines if r["kind"] == "run"]
        self.assertEqual(runs[0]["work"]["pdf.page_images"], 4)
        self.assertEqual(runs[0]["work"]["chat.keystrokes"], 30)

    def test_a_requested_screen_without_metrics_fails(self) -> None:
        # The run in review2/skip.jsonl: an old bench skipped the named screen and still said ok.
        skipping = stub(self.dir, "skipping", OLD, skip=["pdf"])
        self.assert_fails(skipping, "missing pdf: pdf.draw_ms", "--screens", "pdf")

    def test_a_default_screen_without_metrics_fails(self) -> None:
        skipping = stub(self.dir, "skipping", NEW, skip=["text"])
        data = os.path.join(self.dir, "data")
        os.mkdir(data)
        self.assert_fails(skipping, "missing text: text.draw_ms", "--data", data)

    def test_a_missing_timing_fails(self) -> None:
        no_key = stub(self.dir, "no_key", NEW, drop=[line for line in NEW["chat"] if " key_appkit_ms " in line])
        self.assert_fails(no_key, "missing chat: chat.key_appkit_ms")

    def test_a_missing_work_count_fails(self) -> None:
        no_frames = stub(self.dir, "no_frames", NEW, drop=["bench chat work frames 60"])
        self.assert_fails(no_frames, "missing chat: work chat.frames")

    def test_a_zero_work_count_fails(self) -> None:
        zero = dict(NEW, chat=[line.replace("messages 16", "messages 0") for line in NEW["chat"]])
        self.assert_fails(stub(self.dir, "zero", zero), "missing chat: work chat.messages")

    def test_a_nonzero_exit_fails(self) -> None:
        self.assert_fails(stub(self.dir, "exit1", NEW, code=1), "exit 1")

    def linked_data(self) -> tuple[str, str]:
        """A data folder whose classes folder is a relative link to a folder beside it."""
        real = os.path.join(self.dir, "real")
        os.makedirs(os.path.join(real, "c"))
        with open(os.path.join(real, "c", "class.json"), "w") as f:
            f.write("{}")
        data = os.path.join(self.dir, "data")
        os.mkdir(data)
        os.symlink("../real", os.path.join(data, "classes"))
        return data, real

    def test_a_linked_classes_folder_is_copied_through(self) -> None:
        data, real = self.linked_data()
        checking = stub(self.dir, "checking", NEW, check_data=True)
        code, lines, printed = self.run_bench(checking, "--data", data, base=checking)
        self.assertEqual(code, 0, printed)
        self.assertTrue(lines[-1]["data_unchanged"])
        # The runs wrote to their copies, never through the link.
        with open(os.path.join(real, "c", "class.json")) as f:
            self.assertEqual(f.read(), "{}")

    def test_a_link_to_nothing_or_back_is_refused(self) -> None:
        data, real = self.linked_data()
        for target, why in ((os.path.join(self.dir, "gone"), "points to nothing"), (real, "leads back into a folder it is in")):
            link = os.path.join(real, "c", "link")
            os.symlink(target, link)
            out = os.path.join(self.dir, "refused.jsonl")
            cmd = [sys.executable, BENCH_PY, "--base", self.full, "--candidate", self.full, "--data", data, "--out", out]
            p = subprocess.run(cmd, capture_output=True, text=True, timeout=120)
            self.assertEqual(p.returncode, 1, p.stderr)
            self.assertIn(f"bench.py: the link {data}/classes/c/link {why}", p.stderr)
            self.assertFalse(os.path.exists(out))
            os.remove(link)

    def test_a_run_without_ok_fails(self) -> None:
        self.assert_fails(stub(self.dir, "no_ok", NEW, ok=False), 'no "bench: ok" line')


if __name__ == "__main__":
    unittest.main()
