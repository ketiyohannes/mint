# mint native

mint rewritten as a native macOS app in [Blood](https://github.com/anomalyco/blood) (toolchain 0.0.22, pinned in
`package.blood`). The Electron app in the repository root stays the reference for behaviour; the port aims at all of
it, with the same interface.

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
| `scripts/bundle.sh [--release]`     | Builds `out/mint-blood-alpha.app`, signs it ad hoc and smoke-tests it; `--release` also writes the release zip, feed and dmg. See [Packaging](#packaging). |

Do not run `blood run` or `out/mint` without a flag to check a change: both open a window on your screen.

### Smoke run

`--smoke` makes a fresh folder under `$TMPDIR` with its own data folder (or uses `MINT_NATIVE_DATA_DIR` as the data
folder when it is set) and, unless a folder is given, a Markdown fixture to study. It uses the real file system and workers, the Demo provider and an in-memory key store, so it never
reads or writes the Keychain. It first prints where it found the font files and the diagram sandbox, the way the
window finds them (see [Packaging](#packaging)), and fails at `resources` when there are no fonts or the sandbox lacks
`index.html` or `runner.html`. It then creates a course from the folder, answers the intake, gets a plan, a chat reply and a
`/quiz`, then takes the first lesson through every phase to its wrap and closes it. The chat reply must arrive in
streamed pieces, and the run says how many. Each step prints one line and waits at most 60 seconds for the workers; a
failure toast (a file that would not import, say) ends the step at once. A passing run prints `smoke: ok`, removes its temp folder and exits 0. A failing run
prints `smoke: failed at <step>`, keeps the folder for inspection and exits 1.

### The data folder

The app keeps its data in `MINT_NATIVE_DATA_DIR` when set, else `~/Library/Application Support/mint-native/data`. It
never keeps its own data in the Electron app's `MINT_DATA_DIR`; only the import reads that variable. A folder the app owns holds `mint-native.json`. The app writes that
marker only into a folder that is new or empty, or whose every `class.json` it wrote itself (`schemaVersion` 1 or more,
no `trustedDomains`) with nothing else it does not write. Any other folder, such as the Electron app's profile, is
refused with "This folder belongs to the desktop mint app. Choose another data folder." and left byte for byte as it
was. The check reads no settings once the marker is there, so unreadable settings never stop the app from starting.

Beside `settings.json` and `classes/` the folder holds `ui.json` (panel, sidebar and dock layout, the last class,
drafts, reading positions, focus timer; written once per burst of changes), `windows.json` (window bounds and which
panes are detached) and `mint-native.lock`. The lock keeps one copy of the app per data folder: a second copy says
"mint is already open on this data folder." and exits 1.

### Import from mint

`DataDir.import_electron` copies the Electron app's classes from its data folder into the port's own folder. As in that
app, the folder is `MINT_DATA_DIR` when set and not empty, else `~/Library/Application Support/mint/data`
(`electron_data_root`). Settings come over too, field by field. The import only reads that folder, which stays byte for
byte as it was. Each class is copied into `classes/.import-<id>` and renamed into place once whole, stamped with
`schemaVersion`; a class whose id is already there is left alone and counted. The API key is not copied: the learner
types it again.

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

The window loop sleeps until something is due rather than polling. Input and `Cmds.after` timers end its wait; so does
a poke (`platform/wake.blood`), an AppKit event the toolkit drops without a message, which the workers send after each
result and the native view shims after each callback that leaves the loop something to read (a page's message, a text view's change, a page load).
`mint.ui.loop_wait_ms` (`ui/loop_wait.blood`) sets the rest: a deadline for work done by the clock (a lit quote, a
zoomed PDF's sharp pages, an accepted term's form, the update check) and a one-frame tick only while a code run waits
on its web view. With nothing due the loop sleeps the toolkit's full idle wait.

### Boot

Settings and each class are read on their own. A class that cannot be read is hidden and named in a toast; settings
that cannot be read show the defaults, and changes to them are kept in memory so they never overwrite the file.
Settings that are not JSON are set aside as `settings.json.corrupt-<millis>`, and a toast names the copy. Sources that
an import cut short by quitting stored but never listed (a `doc.json` of the class not in `sources.json`) are listed
again, oldest first; a source folder without one is left alone.

Boot runs in two steps. The first reads settings, the key, `ui.json`, `windows.json` and the class metadata, so the
window opens on the last class at once; the second (`IoRequest.Survey`) reads every class's listing in the background
and fills in the sidebar. A learner action taken before the first step answers waits in the queue and runs right
after it, in order.

### Toasts

Notes close after 4 seconds, errors after 9, and at most 3 show at a time; the oldest goes first.

### Windows

The main window opens at 1440 by 920 and can shrink to 1040 by 680. The lesson and the panel can each be detached into
a window of their own; `main.blood` routes each window to its own draw function. On quit the workers get 3 seconds to
finish what they are doing: queued writes still happen, imports that have not started are skipped.

### Native views

AppKit views (the PDF page, web views, text views) sit above the Blood view of a window. A screen declares where one goes
with `v.surface(key, slot, w, h)`, using a slot id from `platform/host.blood`; after each frame the window loop moves
every slot's view to where it was drawn, hides the slots no screen drew and removes them when the window closes. Each
shim in `platform/darwin/` fills its slot through `mint_host_content` (`host_darwin.h`). `UiMetalView` and its
`shellHandle` are private to `pkg/ui`, so `platform/host_tests.blood` checks them against the real class in an unshown
window.

### New classes

A new class's folder is made before anything else is written for it: the class opens and its folder imports only once
the IO worker answers that the folder was created. A folder already there (an id the generator repeated) is never
written to; the class tries a fresh id, up to three, then reports that it could not be created.

## Packaging

`scripts/bundle.sh` (or `npm run bundle:native` from the repository root; options go after `--`) turns a checkout into
a self-contained `out/mint-blood-alpha.app`. It does not touch the Electron app's `npm run release`.

1. In the repository root, run `npm install` and `npm run prepare-runtimes` once. They write the diagram sandbox's
   `resources/diagram-sandbox/vendor` (p5, three) and `pyodide` folders, which git ignores; the script stops and says so
   when a file is missing.
2. In `native/`, run `scripts/bundle.sh`. It builds `blood build mint.main --release`, assembles the bundle, signs it
   ad hoc, checks it with `plutil -lint` and `codesign --verify --deep --strict`, and runs
   `mint-blood-alpha.app/Contents/MacOS/mint --smoke` from `$TMPDIR`, failing unless the smoke run found the fonts and the sandbox
   inside the bundle and ended with `smoke: ok`. `--skip-smoke` leaves the smoke run out.
3. Run the result with `open out/mint-blood-alpha.app`, or copy it to `/Applications`. It uses the same data folder as a
   development build.

The bundle:

```
mint-blood-alpha.app/Contents/
  Info.plist           from scripts/Info.plist.in
  PkgInfo
  MacOS/mint           the release build
  Resources/
    mint.icns          build/icon.icns, the Electron app's icon
    LICENSE
    fonts/             assets/fonts/*.ttf and their licences
    diagram-sandbox/   resources/diagram-sandbox, vendor/ and pyodide/ included
```

The binary finds its resources from its own path, not the working directory: `mint.ui.fonts_dir_for` and
`mint.platform.sandbox_dir_for` answer `Contents/Resources/…` for a binary in `Contents/MacOS`, and
`native/assets/fonts` and `resources/diagram-sandbox` of the checkout for a development build in `native/out`.

`Info.plist` names the app `mint-blood-alpha` with the bundle id `com.ketiyohannes.mint.native`, distinct from the Electron app's
`com.ketiyohannes.mint`, so the two keep their preferences and notifications apart.
`CFBundleShortVersionString` is `NATIVE_VERSION` (`platform/updater.blood`; a unit test keeps `package.blood` the same),
`LSMinimumSystemVersion` is the deployment target the toolchain linked the binary for (macOS 15.0 with 0.0.22), and
`NSRequiresAquaSystemAppearance` is false, so the app follows the system's light or dark mode. Web content may load
plain `http` pages (`NSAllowsArbitraryLoadsInWebContent`), as the Electron app's browser pane does.

The bundle is `mint-blood-alpha.app` (`mint.platform.APP_BUNDLE`), so it sits next to the Electron app's `mint.app` in
`/Applications`. The updater unpacks and installs that same name.

### Releasing

`scripts/bundle.sh --release [--notes notes.html]` also writes into `out/release/`, through `scripts/release_assets.sh`:

- `mint-blood-alpha-<version>-mac-<arch>.zip`: `mint-blood-alpha.app` at the top of the zip, made with `ditto`, as the updater unpacks it.
- `latest-native-mac.yml`: the feed, written by `scripts/feed.sh` in electron-builder's shape: `version`, `files`
  (`url`, base64 `sha512`, `size`), `path`, `sha512`, `releaseDate`, and the notes as a `releaseNotes: |` block.
- `mint-blood-alpha-<version>-mac-<arch>.dmg`: `mint-blood-alpha.app` beside a link to `/Applications`, for a first
  install, as the Electron app's release ships a dmg too. The feed does not name it: the updater reads only the zip.

Before it finishes, the script unpacks the zip again and checks it as `mint.platform.stage_update` will after a
download: the version in its `Info.plist` and its signature. It attaches the dmg without browsing it (`hdiutil attach
-nobrowse`) and checks the bundle and the link inside the same way. `scripts/release_assets_tests.blood` runs the
script on a small signed stand-in bundle. `scripts/feed_tests.blood` runs `feed.sh` on a stand-in
zip and checks the feed against the updater itself: `parse_feed`, `pick_zip`, `checksum_matches`, and `check_feed` and
`download_update` against a stubbed server.

To publish, bump `NATIVE_VERSION` and `package.blood`'s version together, bundle with `--release`, and attach the three files
to the GitHub release `v<version>` of `ketiyohannes/mint`. The app reads
`https://github.com/ketiyohannes/mint/releases/latest/download/latest-native-mac.yml`, so the release must be the latest
one; the Electron app's `latest-mac.yml` and zips can sit beside them, since every name differs. To try an update
before publishing, serve `out/release/` over HTTPS and start the installed app with `MINT_UPDATE_FEED` set to the feed's
address: the zip is fetched from beside it.

### Not done

- Notarisation. The bundle is signed ad hoc (`codesign --sign -`), with no Developer ID and no hardened runtime, so
  Gatekeeper asks before the first launch of a downloaded copy (Control-click, then Open, or allow it in System
  Settings, Privacy & Security). Notarising needs an Apple Developer ID certificate, `codesign --options runtime
  --timestamp --sign "Developer ID Application: …"`, `xcrun notarytool submit --wait` and `xcrun stapler staple`.
- A new ad-hoc signature each build means macOS asks again before an updated copy reads the saved API key from the
  Keychain.
- Only the build machine's architecture: there is no universal or `x64` build.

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
| `app/`      | `State`, `Msg` and the pure `update`; one file per feature; the IO and model workers and the cancel board they share. |
| `ui/`       | One file per screen, page and card, drawn with `pkg/ui`; the Markdown renderer (`rich.blood`); `Screen`, which wraps `app.State` with view-only state. |
| `platform/` | The native view host and the Objective-C shims in `platform/darwin/`; the web view and the updater. |
| `main.blood`| The window loop, the Keychain write-through, and the `--smoke` and `--probe-api` modes.           |

### One file per feature

The shared files (`app/state.blood`, `app/msg.blood`, `app/update.blood`, `app/io.blood`, `ui/screen.blood`,
`ui/view.blood`) only nest. Each feature in `app/<feature>.blood` defines its own message enum, state struct and
`update_<feature>(mut State, move <Feature>Msg)`; `Msg`, `State`, `JobPurpose` and `IoRequest` hold one variant or field
per feature (`Msg.Notes(NotesMsg)`, `State.notes`, `JobPurpose.Notes(NotesJob)`, `IoRequest.Exports(ExportsIo)`), and
`update`, the IO worker and the model job handlers pass each one to the feature's file. A feature's on-screen choices
follow the same rule in `ui/screen.blood` (`Msg.Text(TextMsg)` and `Screen.text`, handled in `ui/text_box.blood`).
`ui/view.blood` calls one function per page (`panel_page`) and per card (`feature_card`), each in its own file.
Timers go through `State.after(millis, msg)`, which `update` turns into commands.

Only `store/` and `agent/` reach the outside world, through services that tests replace (`std.sys.MemFs`,
`http.Client.Stub`, `CredentialHost.Memory`, the Demo runtime). Model output changes state only after it decodes and
passes a check in code, and every job has a Demo answer.

## JSON compatibility

`model/` reads and writes the Electron app's files, all of them: camelCase keys, string enums such as `"in-progress"`,
tagged unions on `kind`. Optional TS fields are `Option` and are left out when empty. `electron_fixtures_tests.blood`
round-trips files in the Electron app's own shapes. Differences:

- `settings.json` and `class.json` gain `schemaVersion: 1`; a file without it reads as version 0.
- Settings are read field by field: one bad field falls back to its default and keeps the others.
- `WidgetAnswer` never touches disk; skipping questions is its own `skip-questions` variant.
