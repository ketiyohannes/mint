# mint in Blood

The Blood rewrite of mint, growing next to the Electron app until it reaches parity. It needs
Blood 0.0.22 on macOS 15+ arm64 and Clang 16 or newer. `blood fmt` does not exist yet.

```sh
blood/scripts/check      # parity map, package uses, locked packages, check, tests, lint, both binaries; no GPU, no window
blood/scripts/render     # one offscreen frame of the app as blood/out/welcome.png; needs Metal
blood/scripts/roundtrip  # command and event round trips under Runner.open_headless; needs Metal
blood/scripts/quit       # worst-case quit, timed from outside the process, also with a child that keeps starting others; no window
blood/scripts/secrets    # a saved key reaches only the secret store, checked from outside; --breaks plants a leak per channel
blood/scripts/refuses    # every way to leak a model.Secret, and an unanswered op, fails to compile
blood/scripts/verify SNN # runs the tests the parity registry lists for a slice; --breaks proves each one catches its break
```

Every script takes `--help`. None opens a window: `check` never runs the app, `render` runs
only the test host, which draws to a headless surface and refuses if the host has an
`NSWindow`, and `roundtrip` and `quit` run the test-only probe. Never run `out/mint` or
`blood run` to check a change. `secrets` runs the probe too.

Run `blood check` and `blood test` from `blood/` while working; CI needs both because a test can
pass while `check` fails.

## Layout

```
workspace.blood     members app and packages/*, toolchain 0.0.22
package.lock        one lock for the workspace; commit it, never .blood/ or out/
app/                package mint, entry mint.main
  mint.blood        root State, Msg, WindowId, draw, update, and saving a secret from the root;
                    the side region shows the pane the shell picks, the timer sits in the bar
  seams.blood       the host side of each turn: one view per place a feature holds, each seam
                    emptied into the host, host events turned back into feature messages, settled
                    before the loop sleeps, and what this build cannot do told once
  notices.blood     refused and failed requests, shown until the learner dismisses them
  router.blood      holds intents until their class has loaded
  runtime.blood     the state thread, the job host, the bounded queues and the wake pipe, and the
                    thread that kills a stopped job's children 2 s after SIGTERM (`TERM_GRACE_NS`)
                    if the job still holds them
  main.blood        the shell: declares windows, runs ui.app.Runner, stamps the clock and the
                    learner's local day before each message, serves the host and quits by the deadline
packages/model/     commands, events, intents and the outbox; uses nothing
packages/policy/    which web addresses may be fetched: parsing, private addresses, redirects, DNS
                    answers, trusted sites, import limits and release downloads, and finding links
                    in typed text; uses model
packages/shell/     the shell's bar, its main and side regions, and the buttons that pick the side pane
packages/chat/      the chat feature
packages/lessons/   the lessons feature
packages/browser/   the Browser tab: where a class's browser view goes, and Add to class
packages/editor/    the code and notes editors in editor views, and the larger editor
packages/modes/     simple classes and quick courses: the contents list and its Explain
packages/notes/     the class's notes and the open note in its editor
packages/reader/    a source's sections and blocks, highlights and the selection
packages/sandbox/   the diagrams shown in chat, each in its own diagram view, at most eight at once
packages/settings/  the tutor and its test, the Anthropic key, the look and the focus rhythm
packages/timer/     the focus timer in the bar and today's tally
packages/host/      native views, page messages, the secure field and sound; Memory layers for
                    tests (steered through MemoryControl), and Unavailable and Silent layers the
                    app runs on until S02
packages/kit/       palettes and the theme drawn from one
packages/richtext/  the directives a tutor may write inside its Markdown
packages/agents/    the tutors mint can ask; Demo offline (no view reaches it yet)
packages/learning/  mint's learning rules, decided by code (no view reaches it yet)
packages/net/       fetching through macOS's curl, one hop at a time (no view reaches it yet)
packages/sources/   turning a learner's materials into a source (no view reaches it yet)
packages/migrate/   importing the Electron app's export, for `services.Importer` (no view reaches it yet)
packages/updates/   signed releases and installing one (no view reaches it yet)
packages/store/     the disk, documents that keep fields they do not know, class folders, settings
                    and the secret store
packages/services/  the state the state thread owns, every request's answer, jobs, children (each
                    group killed until it is empty, and the last 64 KiB of each stderr kept), the
                    provider and the importer
packages/welcome/   the in-memory welcome tour
packages/fixtures/  test-only: a scripted provider, children that say when they are ready (one
                    ignores SIGTERM, one keeps starting others, one floods stderr), a disk whose
                    saves can be held, and TZ for this process
packages/replay/    test-only: the answers today's TypeScript recorded in golden/answers
packages/probe/     test-only binary behind scripts/roundtrip, scripts/quit and scripts/secrets
packages/testhost/  test-only: offscreen PNG render of mint.draw and the window guard
scripts/            check, render, roundtrip, quit, secrets, refuses, verify and golden
```

A feature is a package under `packages/<name>/` that exports `State`, `Msg`,
`draw(State, mut ui.View<Msg>)` and `update(mut State, Msg, mut ui.Cmds<Msg>)`; a feature that
talks to the runtime also takes `mut model.Outbox`. The root holds one field and one `Msg`
variant per feature and lifts it with `View.scope`, so a feature's keys sit under its scope
(`root/shell/regions/main/chat/...`) and its messages reach only its own state. Commands are
mapped by hand (`Cmds.new`, then `drain`), because Blood refuses `Cmds.scope` once the root
state is not `Copy`. Each slice owns its directory, manifest and native code.

Directories later slices will add, none of which exist yet:

- `packages/<name>/native/macos/` for a package's Objective-C, linked through its own `ffi` block.
- `web/` for the embedded web content a native view shows.
- `workers/` for background work.

## Who owns state

- Blood owns all app state: one `mint.State` in the shell, changed only by `mint.update`.
  `draw` and `update` are pure and take no services, so tests drive them through
  `ui.FakeShell` without a GPU.
- Every window draws from that same state. `WindowId` names the windows, the shell declares them
  each turn, and a second window is one more `WindowId` variant and `sh.window` call.
- Native views (a web view, a PDF page) get a slot from `View.surface`. The host receives a copy
  of the slot's geometry and an opaque handle; it never reads or writes Blood state and reports
  back only as messages.
- Workers get copied inputs and send results back as messages. They never own or hold app
  state.

## What the store does

- **Durable saves.** Every write of a class file, the settings or an interface document goes
  through `store.Disk`. `Disk.Live` writes a temporary file beside the old one, flushes it through
  the drive's own cache (`F_FULLFSYNC`), renames it over the old one and flushes the folder, so a
  crash at any step leaves the old file or the new one, whole. Each save waits for the drive, about
  8 ms on KT's Mac (provisional), so the store writes only what changed. The /teach exports, which
  are made again from the state, use `Disk.save_rebuilt`: the same atomic rename with no flush.
- **Damaged files.** A file that is not JSON is set aside as `<file>.corrupt-<unix ms>` and mint
  starts it afresh, as Electron does; a `class.json` set aside makes the class missing. A file that
  is valid JSON in a shape mint does not know, perhaps from a newer mint, is reported as
  `store.Corrupt` and never written over. Keys mint does not know survive every save.
- **Class folders** (`ClassStore`) in Electron's layout, and **settings** (`Settings`) cleaned on
  read and patched in place.
- **The profile.** `Profile.pick` chooses the data folder: the shipped app's, a source build's own
  `mint-blood-dev` beside it, or one named by `MINT_USER_DATA` or `MINT_DATA_DIR`. `Profile.lock`
  takes the data folder's lock before anything is written there and keeps a second copy out.
- **Secrets.** `SecretStore.Keychain(profile.keychain())` keeps keys in the Keychain under the
  profile's own name, over `store.Keychain.Live` and `store.KeychainSys`; tests use
  `SecretStore.Memory`, and the real Keychain is touched only on GitHub's throwaway Mac.
- **The /teach exports.** `ClassStore.write_exports(class)` writes MISSION, RESOURCES, GLOSSARY,
  CURRICULUM, CONTENTS, COURSE, `learning-records/`, `notes/` and `reference/` from the class's
  state, byte for byte as Electron writes them. A file whose text is unchanged is not written
  again, and what no longer belongs in the three folders is removed. A link there is unlinked and
  never followed, so nothing outside the class folder is touched. A crash part way, or a power cut,
  leaves some exports old, empty or missing, never `class.json` or `state/`, and the next call
  repairs them. The
  glossary is sorted as Node's `localeCompare` sorts Latin text, from a table derived from ICU;
  other scripts sort by code point.

Left to S08 and S09: S08 decides when exports are written (Electron waits 400 ms after a change)
and cancels them when a class is deleted. S09 wires the profile and its lock before the state
thread starts, and the Keychain: it provides `store.KeychainSys`, `store.Keychain.Live` and
`store.SecretStore.Keychain(profile.keychain())`, calls `forget_retired` once at start, and keeps
every call that reaches the Keychain off the state thread. Until then the app runs on
`SecretStore.Unavailable`, so saving a key is refused with Electron's message. An unreadable
interface document is renamed at start by the state thread; an entry of one that mint cannot read
is left out and kept on disk, and a document a newer mint wrote is shown as defaults and never
written in that run.

## Importing from Electron

`model.MigrateOp.Import` asks to import the export in a folder. The state thread answers it once,
as every request: `Event.Importing` says how far it got and belongs to no class, `Event.Imported`
brings the settings, class list and interface changes, and the answer is
`Reply.Imported(ImportReport)`, which names every file of the export as brought over, already
here and left alone, or left out with why. Stop with its request ends it before anything is put in
place. S18 does the work by implementing `services.Importer`: `prepare` runs as a job, `place` on
the state thread. Until then `Runtime.serve` provides `Importer.NotBuilt`, which answers every
import as not in this build; with S18's importer, the app calls `Runtime.serve_with_importer` and
provides it.

## Tests

| Where | What |
| --- | --- |
| `packages/model/command_tests.blood` | request ids, coalescing, failure and refusal words, free text cut where Electron cuts it |
| `packages/model/desk_tests.blood` | the desk follows events, `Started` and early changes; progress and ready PDF pages survive opening a class; an import's progress and the refresh it brings |
| `packages/model/unknown_tests.blood` | fields a newer version wrote survive a save, also when list elements move |
| `packages/model/{golden,ids,interface,records}_tests.blood` | model types against Electron's recorded answers, ids and stamps both ways, interface state as Electron's `localStorage` kept it (a blank draft goes, a check box that leaves the screen stops being shown, both lesson widths, web pages only), records |
| `packages/policy/links_tests.blood` | finding links as Electron's links.ts does, replayed from its recorded answers |
| `packages/policy/*_tests.blood` | web address policy: golden, hostile, oracle and parity cases |
| `packages/store/classes_tests.blood` | class folders in Electron's layout, files set aside or reported, late writes that never revive a class, unreadable folders |
| `packages/store/crash_tests.blood` | a crash at every step of a save leaves the old file or the new; a save that does not flush is caught |
| `packages/store/electron_tests.blood` | class folders Electron wrote open, are edited, and keep their meaning and unknown keys |
| `packages/store/exports_tests.blood` | the /teach exports against Electron's recorded answers, unchanged files left alone, nothing left behind, a crash at every step and an empty export repaired, no name leaving the class folder, links unlinked and never followed |
| `packages/store/settings_tests.blood` | settings cleaned and patched as Electron's `SettingsStore.update` answers, in order |
| `packages/store/profile_tests.blood` | the profile folders, the lock, links where the lock goes, the lock across processes |
| `packages/store/secrets_tests.blood` | keys read once and held, refusals, retired keys, one key per profile, wiped bytes |
| `packages/store/keychain_tests.blood` | the live Keychain round trip, only on GitHub's throwaway Mac |
| `packages/learning/learning_tests.blood` | mastery, reviews and independence against Electron's recorded answers |
| `packages/learning/{contents,curriculum,quick}_tests.blood` | contents lists, plans and quick courses validated as Electron validates them |
| `packages/model/slug_tests.blood` | `slugify` and `js_lower` as Electron's |
| `packages/services/jobs_tests.blood` | job keys and reports |
| `packages/services/answers_tests.blood` | every request answered exactly once over random command sequences (seeded) |
| `packages/services/refusals_tests.blood` | a command naming nothing known is refused with its reason and changes nothing |
| `packages/services/start_tests.blood` | an interface document that can be neither read nor kept aside is never written over |
| `packages/services/interface_tests.blood` | a newer mint's drafts are never written over; entries mint cannot read stay on disk; a failed save is retried |
| `packages/services/import_tests.blood` | an import's job, progress, report and refresh; Stop, a second import, a build without the importer |
| `packages/welcome/welcome_tests.blood` | `update` transitions, labels, copy |
| `packages/{chat,lessons,shell}/*_tests.blood` | each feature's own state and drawing |
| `app/app_tests.blood` | clicks through `ui.FakeShell` reach only the welcome state, keyed layout, the shell's window |
| `app/regions_tests.blood` | features in shell regions get their own clicks; the busy notice |
| `app/features_tests.blood` | every feature through the root: its clicks reach only its state, panes keep their state, the palette, the host seams emptied each turn |
| `app/views_tests.blood` | one view per place, kept while its feature holds it; page messages reach their own feature or are dropped |
| `app/settle_tests.blood` | what a host event makes reaches the state thread or its view in the same turn; a flood is bounded and woken |
| `app/day_tests.blood` | the focus tally's day turns at local midnight, across daylight saving |
| `app/notices_tests.blood` | a refused request shows one notice until it is dismissed; a draft reaches the desk in the same turn |
| `app/intents_tests.blood` | intents wait for their own class to load and arrive once, in order |
| `app/roundtrip_tests.blood` | commands and events over real threads and the wake pipe |
| `app/stop_tests.blood` | Stop while more jobs than threads are stalled; Stop behind a held save is answered once the save ends |
| `app/term_tests.blood` | a stopped or deleted job's children get SIGTERM, then SIGKILL after the grace period; quit inside it |
| `app/group_tests.blood` | a child that keeps starting others leaves nothing in its group once its job ends it (50 runs) |
| `app/stderr_tests.blood` | a child that writes 512 MiB to stderr leaves mint's memory bounded, its stdout whole and its stderr's tail kept |
| `app/import_tests.blood` | an import over real threads: not in this build, stopped through its request id, placed |
| `app/delete_tests.blood` | deleting a class answers its live requests and drops their late results |
| `app/burst_tests.blood` | every edit of a burst is sent while a save is held, the queues stay bounded and the last text is kept; a full backlog refuses |
| `app/{turn,wake,child,quit,data}_tests.blood` | the UI turn, waking (at least 8 s of rounds, and on until 2,000 of them were split), children, quit by the deadline while another thread holds the children's lock and its own kill of children that ignore SIGTERM, data folder |
| `app/secret_tests.blood` | a secret from the root reaches the store; refused, stopped, queued at quit or with no room; Save key through a secure field open while settings shows it |
| `app/hooks_tests.blood` | the scripted provider, the held disk save, what a failed job shows, a child's environment and folder |
| `app/started_tests.blood` | interface state from one run is on the desk in the next; an unreadable document is kept aside |
| `packages/testhost/testhost_tests.blood` | step mapping, blank-frame detection, guard on a null host |

Two tables are generated from Node's own Unicode data: `packages/model/slug_table.blood` by
`node packages/model/slug_table.mjs` and `packages/learning/letters_table.blood` by
`node packages/learning/letters_table.mjs`. Each script takes `--check`, which fails when the
committed table differs from what this Node gives.

The threaded tests prove by order, not by speed: a save, a lock or a child is held until the test
has seen what it must. A clock only caps how long a failing run waits, or is mint's own deadline,
as quit's is. Timings are printed, not asserted; the plan's speed budgets are for `scripts/perf`
on an idle Mac.

CI (`.github/workflows/blood.yml`) installs the pinned release archive, verifies its SHA-256,
runs `scripts/check`, then probes Metal with `scripts/render --allow-no-gpu`, because GitHub's
macOS runners may have no GPU. On a real Mac, `scripts/render` must write the PNG.
