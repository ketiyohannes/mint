# mint native

The core of mint rewritten as a native macOS app in [Blood](https://github.com/anomalyco/blood) (toolchain 0.0.22,
pinned in `package.blood`). The Electron app in the repository root stays the reference for behaviour.

## Commands

Run these in `native/` with `~/.blood/bin` on `PATH`.

| Command                             | What it does                                                                |
| ----------------------------------- | --------------------------------------------------------------------------- |
| `blood test`                        | Unit tests (`*_tests.blood` beside each file).                              |
| `blood check`                       | Types, ownership and effects for the whole package.                         |
| `blood lint`                        | Style and dead-code lints.                                                  |
| `blood build mint.main -o out/mint` | Builds the app binary.                                                      |
| `out/mint --smoke [folder]`         | Runs a whole course headless on the Demo runtime. Never opens a window.     |
| `out/mint --probe-api`              | Checks `ANTHROPIC_API_KEY` against the Anthropic API and prints the result; exits 1 unless it is ready. |
| `out/mint`                          | Opens the app window.                                                       |

Do not run `blood run` or `out/mint` without a flag to check a change: both open a window on your screen.

### Smoke run

`--smoke` makes a fresh folder under `$TMPDIR` with its own data folder (or uses `MINT_NATIVE_DATA_DIR` as the data
folder when it is set) and, unless a folder is given, a Markdown fixture to study. It uses the real file system and workers, the Demo provider and an in-memory key store, so it never
reads or writes the Keychain. It creates a course from the folder, answers the intake, gets a plan, a chat reply and a
`/quiz`, then takes the first lesson through every phase to its wrap and closes it. The chat reply must arrive in
streamed pieces, and the run says how many. Each step prints one line and waits at most 60 seconds for the workers; a
failure toast (a file that would not import, say) ends the step at once. A passing run prints `smoke: ok`, removes its temp folder and exits 0. A failing run
prints `smoke: failed at <step>`, keeps the folder for inspection and exits 1.

### The data folder

The app keeps its data in `MINT_NATIVE_DATA_DIR` when set, else `~/Library/Application Support/mint-native/data`. It
never reads the Electron app's `MINT_DATA_DIR`. A folder the app owns holds `mint-native.json`. The app writes that
marker only into a folder that is new or empty, or whose every `class.json` it wrote itself (`schemaVersion` 1 or more,
no `trustedDomains`) with nothing else it does not write. Any other folder, such as the Electron app's profile, is
refused with "This folder belongs to the desktop mint app. Choose another data folder." and left byte for byte as it
was. The check reads no settings once the marker is there, so unreadable settings never stop the app from starting.

### The API key in the window

The Keychain binding is not thread-safe, so the workers use an in-memory copy of the key that the app fills from the
Keychain at start. Only the window thread changes the key: saving or removing one in Settings writes the Keychain
first, then the in-memory copy, in the order the learner asked, before any later action can start a model job. No
worker request carries a key, so an older key can never be written back after a newer change. If the Keychain refuses,
the change is dropped and a toast reports it.

### Workers and shutdown

`mint.app.with_workers` runs the window loop beside one IO worker (file writes in order, and imports) and three model
workers. Each model request gets its own `CancelSource` on the cancel board, so Stop, deleting a chat or class, and
closing the app reach the runtime mid-request. On close, requests stop, model work is cancelled, and the IO worker
finishes every queued write before the app exits.

### Boot

Settings and each class are read on their own. A class that cannot be read is hidden and named in a toast; settings
that cannot be read show the defaults, and changes to them are kept in memory so they never overwrite the file.
Settings that are not JSON are set aside as `settings.json.corrupt-<millis>`, and a toast names the copy. Sources that
an import cut short by quitting stored but never listed (a `doc.json` of the class not in `sources.json`) are listed
again, oldest first; a source folder without one is left alone. Until boot answers, learner actions are refused and
the folder buttons are disabled.

### New classes

A new class's folder is made before anything else is written for it: the class opens and its folder imports only once
the IO worker answers that the folder was created. A folder already there (an id the generator repeated) is never
written to; the class tries a fresh id, up to three, then reports that it could not be created.

## Modules

Root namespace `mint`, one folder per module:

| Folder      | Holds                                                                                             |
| ----------- | ------------------------------------------------------------------------------------------------- |
| `model/`    | Plain domain types with `@derive(std.Json)`, ids (`id_from_bytes`) and timestamps (`iso`).        |
| `store/`    | Data folder, atomic JSON files, settings, the Keychain secret.                                    |
| `learning/` | Deterministic rules: mastery, topic status, reviews, independence, curriculum checks.             |
| `sources/`  | PDF, Markdown and text import into sections and blocks; `content.md` rendering.                   |
| `agent/`    | The `Runtime` service (`runtime.blood`) and its Live (Messages API) and Demo layers.              |
| `jobs/`     | Prompts, JSON schemas, output checks and Demo answers for each model job.                         |
| `app/`      | `State`, `Msg` and the pure `update`; the IO and model workers and the cancel board they share.  |
| `ui/`       | Screens drawn with `pkg/ui`: sidebar, chat, study dock, sources and lessons panel, settings, the Markdown renderer (`rich.blood`), and `Screen`, which wraps `app.State` with view-only state. |
| `main.blood`| The window loop, the Keychain write-through, and the `--smoke` and `--probe-api` modes.           |

Only `store/` and `agent/` reach the outside world, through services that tests replace (`std.sys.MemFs`,
`http.Client.Stub`, `CredentialHost.Memory`, the Demo runtime). Model output changes state only after it decodes and
passes a check in code, and every job has a Demo answer.

## JSON compatibility

`model/` reads and writes the Electron app's files: camelCase keys, string enums such as `"in-progress"`, tagged
unions on `kind`. Optional TS fields are `Option` and are left out when empty. Differences:

- Enums list the ported scope only (for example `SourceKind` is `pdf | markdown | text`), so a record of a dropped
  kind fails to decode and the store skips it. `ClassMode` keeps `simple` and `quick` so such classes are recognised.
- Fields of dropped features (fonts, focus, trusted domains, video ids) are skipped on read and not written.
- `settings.json` and `class.json` gain `schemaVersion: 1`; a file without it reads as version 0.
- `WidgetAnswer` never touches disk; skipping questions is its own `skip-questions` variant.

## Scope

Kept: course mode with the learner's own materials (PDF, Markdown, text), the Teach tutor style, the Claude Messages API
and Demo runtimes, the learning rules, atomic JSON state, settings and the Keychain key.

Dropped: Simple and Quick modes, the Coach style UI, trusted-source search, diagrams, learner code, Codex, YouTube,
Word, HTML, notes, annotations, the updater, popout windows and exports.
