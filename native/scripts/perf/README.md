# Performance harness

Two scripts compare a base build of the native app with a candidate build:

- `bench.py` runs the headless frame benchmark (`native/bench.blood`). It opens no window.
- `visible.py` launches the real app and measures startup, memory and idle cost. **It opens a
  window on screen for every run.** Only run it when that is acceptable.

Both scripts alternate the two builds, A B, B A, A B and so on, so drift in machine load hits both
arms equally. Both write one JSON line per run as it finishes, failures included, then a summary
line. They never open the data folder you give them. Each takes one snapshot of the folder, copies
that snapshot for every run, and deletes each copy afterwards. At the end they check that the
folder and the snapshot are byte for byte unchanged. Links in the folder are copied through, so a
run never writes through a link into the original. A link that points nowhere, or back into a
folder that holds it, stops the script before any run.

Python 3.9 or newer, macOS only. No packages needed.

## Build the two arms

From `native/`, with `export PATH=~/.blood/bin:$PATH`:

```sh
# Candidate: the working tree.
blood build mint.bench --release -o out/bench
blood build mint.main --release -o out/mint

# Base: any commit, built in a throwaway copy so the working tree is untouched.
base=$(mktemp -d)
git archive <base-commit> native | tar x -C "$base"
mkdir "$base/native/.blood" && cp -cR .blood/pkgs "$base/native/.blood"
(cd "$base/native" && blood build mint.bench --release -o ../bench && blood build mint.main --release -o ../mint)
cp "$base/bench" out/bench-base && cp "$base/mint" out/mint-base && rm -rf "$base"
```

## Headless frames: `bench.py`

```sh
python3 scripts/perf/bench.py --base out/bench-base --candidate out/bench \
    --data "$HOME/Library/Application Support/mint-native/data" --k 5 --out bench-runs.jsonl
```

| Flag | Default | Meaning |
| --- | --- | --- |
| `--k` | 5 | Runs per arm. |
| `--data` | none | The folder to snapshot. Without it only `welcome` and `chat` run, on fixtures. |
| `--screens` | all | Passed to the bench. Named screens must all run. |
| `--bench-k`, `--budget-ms` | 30, 8000 | Samples per screen inside one run, and its time cap. |
| `--timeout-s` | 600 | A run taking longer counts as failed. |

Before timing, each binary is run once with `--k 0`. The bench refuses that value before doing any
work, so the run is cheap. It means macOS has already checked the signature of a newly built
binary, which otherwise adds about 0.3 to 0.5 s to the first `process_to_main_ms`.

The exit status is 1 if any run failed or if the data folder changed. `bench.py` does not take a
bench's word for it: a run of either arm fails when the bench exits non-zero or times out, prints no
`bench: ok`, or leaves any requested screen without one of its timings or work counts, or with a
count of 0. The requested screens are those in `--screens`, or else `welcome` and `chat`, plus `pdf`
and `text` with `--data`. What each screen must print mirrors `bench_required` in `bench.blood`.
Each run's JSON has `missing` (per screen) and, when it failed, `why`. The summary line lists the
failed runs of each arm, and the table on screen starts with them.

Builds at or before 7d5158b print their work counts as sentences (`bench chat messages 16`).
`bench.py` reads those too, and does not ask them for the frame count they never print.

`mint.bench --data` run on its own copies links through in the same way. A link it cannot copy
fails the screen with the link's path.

Check `bench.py` itself, with stub benches and no build:

```sh
python3 scripts/perf/test_bench.py
```

## Visible launches: `visible.py`

```sh
python3 scripts/perf/visible.py --base out/mint-base --candidate out/mint --k 5 --out visible-runs.jsonl
```

| Flag | Default | Meaning |
| --- | --- | --- |
| `--k` | 5 | Measured runs per arm. Without `--base`, only the candidate runs. |
| `--data` | `~/Library/Application Support/mint-native/data` | The folder to snapshot. |
| `--reopen` | `latest` | The class the snapshot reopens: a class id, `latest`, or `none` for the folder as it is. It is written as `lastClass` into the snapshot's `ui.json` only. |
| `--warmup` | 1 | Launches per arm before the measured runs. They are recorded with `"warmup": true` and left out of the summary. |
| `--settle-s` | 5 | Wait after the ready milestone before reading the footprint. |
| `--idle-s` | 10 | Length of the idle window for CPU and wake-ups. |
| `--ready-timeout-s` | 60 | A launch with no ready milestone by then fails. |

Each run:

1. Copies the snapshot.
2. Starts the binary with `MINT_NATIVE_DATA_DIR` set to the copy and `MINT_STARTUP_TRACE=1`.
3. Waits for the ready milestone: `first_class_frame`, or `first_booted_frame` for builds that do not
   print it.
4. Sleeps until `--settle-s` after that milestone's own timestamp.
5. Reads the footprint, waits `--idle-s` with no input, and reads usage again.
6. Sends SIGTERM (SIGKILL after 10 s), then deletes the copy.

If a key is saved in the Keychain under `mint-native`, a newly built binary may get a Keychain
access prompt. That prompt blocks the run.

## Metrics

### `bench` (per screen, in ms)

| Metric | What it times |
| --- | --- |
| `draw_ms` | `draw_window` alone, inside the frame. |
| `frame_ms` | One forced frame: draw, layout, tessellation and the Metal present. |
| `turn_ms` | `frame_ms` plus the native views' turns (text, marks, reader, PDF pages). |
| `key_ms` | One typed character until the frame that shows it is presented (`chat`, `pdf`). |
| `key_appkit_ms`, `key_seen_*`, `key_shown_*` | The parts of `key_ms`: the text view's insert, then each of the two turns' frame and host time. |
| `startup.process_to_main_ms` | From the kernel starting the process to `main`. |
| `startup.headless_first_frame_ms` | The first headless frame, before boot. |
| `startup.<screen>_load_ms` | Boot plus loading the class. The part spent in store reads is `_load_io_ms`. |
| `startup.<screen>_open_ms` | Opening the source in the reader (`pdf`, `text`). |

Each screen prints the median, p95, min, max and sample count (`n`) of its samples. The first two
samples are warm-up and are dropped, unless one takes over a second. `bench.py` reports the spread
of each run's median across runs.

Work counts (`bench <screen> work <what> <n>`) say what was timed: `frames`, `messages`, `pages`,
`page_images`, `blocks`, `keystrokes` and `key_frames`. A count of 0 fails the screen.

These are warmed, headless turns. They do not measure interactive startup, the PDF render queue
under real scrolling, or input-to-photon latency.

### `visible` (per launch)

| Metric | Definition |
| --- | --- |
| `milestones_ms.*` | Milliseconds from the kernel starting the process to each milestone (`platform/startup_trace.blood`). |
| `footprint_settled_mb` | `ri_phys_footprint` from `proc_pid_rusage`, `--settle-s` after ready. This is the number Activity Monitor shows as Memory. |
| `footprint_idle_end_mb` | The same, at the end of the idle window. |
| `idle_cpu_pct` | User plus system CPU time over the idle window, as a share of one core. |
| `idle_wakeups_per_s` | `ri_pkg_idle_wkups` per second: wake-ups from package idle. |
| `interrupt_wakeups_per_s` | `ri_interrupt_wkups` per second. |

The startup milestones, in launch order:

| Milestone | When it fires |
| --- | --- |
| `main_entered` | `main` starts. |
| `data_booted` | Boot has read the data folder, before the window opens. Only window launches print it, not `--smoke`. |
| `loop_started` | The loop's first turn. |
| `window_opened` | A window starts its first frame. |
| `first_frame` | That first frame is presented. |
| `first_booted_frame` | The first frame with boot's data is presented. |
| `first_class_frame` | The first main-window frame drawn with the open class loaded is presented. |

A launch that reopens no class never prints `first_class_frame`.

## Noise floors

Measured on 2026-12-28 with an A/A session: the same candidate binary as both arms, `--k 3`,
default bench settings, and a copy of the real data folder (one class, six sources, 230 MB). The
machine was busy, with a load average of 10 to 13. Treat a base-to-candidate difference smaller
than these as noise:

| Metric | Largest A/A difference in medians |
| --- | --- |
| `key_ms` | 2% |
| `frame_ms`, `turn_ms` | 7% |
| `draw_ms` | 12% |
| `key_*` parts (under 1 ms each) | 18% |
| `startup.*` (one value per run) | 40% |

Within one arm, run medians spread more: up to 85% (min to max) for `draw_ms` and up to 67% for
`frame_ms`. A first exec of a newly copied binary gave a `process_to_main_ms` of 284 ms against
about 10 ms, which is why the scripts now warm up.

On a quiet machine the floors should be lower but have not been measured. Record the load average
next to any claim. Use `--k 5` or more and compare medians. A gain smaller than the floor above
needs more runs, not a smaller sample. No floor has been measured for `visible.py` yet: it has run
only once, with `--k 1`.

## Rules

- Never point either script at a profile that mint is using. Quit mint first. Copying a folder while
  the app writes it gives a torn snapshot, and the scripts stop if the copy differs from the source.
- Keep the JSON Lines files. A claimed gain needs its raw runs, including the failed ones.
