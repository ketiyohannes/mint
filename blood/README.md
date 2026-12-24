# mint in Blood

The Blood rewrite of mint, growing next to the Electron app until it reaches parity. It needs
Blood 0.0.22 on macOS 15+ arm64 and Clang 16 or newer. `blood fmt` does not exist yet.

```sh
blood/scripts/check    # locked packages, check, tests, lint, both binaries; no GPU, no window
blood/scripts/render   # one offscreen frame of the app as blood/out/welcome.png; needs Metal
```

Both scripts take `--help`. Neither opens a window: `check` never runs the app, and `render`
runs only the test host, which draws to a headless surface and refuses if the host has an
`NSWindow`. Never run `out/mint` or `blood run` to check a change.

Run `blood check` and `blood test` from `blood/` while working; CI needs both because a test can
pass while `check` fails.

## Layout

```
workspace.blood     members app and packages/*, toolchain 0.0.22
package.lock        one lock for the workspace; commit it, never .blood/ or out/
app/                package mint, entry mint.main
  mint.blood        root State, Msg, WindowId, draw, update
  main.blood        the shell: declares windows and runs ui.app.Runner
packages/welcome/   the first feature: the in-memory welcome tour
packages/testhost/  test-only: offscreen PNG render of mint.draw and the window guard
scripts/            check and render
```

A feature is a package under `packages/<name>/` that exports `State`, `Msg`,
`draw(State, mut ui.View<Msg>)` and `update(mut State, Msg, mut ui.Cmds<Msg>)`. The root holds
one field and one `Msg` variant per feature and lifts it with `View.scope` and `Cmds.scope`, so
a feature's keys sit under its scope (`root/welcome/card/nav/buttons/next`) and its messages
reach only its own state. Each slice owns its directory, manifest and native code.

Directories later slices will add, none of which exist yet:

- `packages/<feature>/` for each screen or panel, and `packages/<name>/` for domain logic with no UI.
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

## Tests

| Where | What |
| --- | --- |
| `packages/welcome/welcome_tests.blood` | `update` transitions, labels, copy |
| `app/app_tests.blood` | clicks through `ui.FakeShell` reach only the welcome state, keyed layout, the shell's window |
| `packages/testhost/testhost_tests.blood` | step mapping, blank-frame detection, guard on a null host |

CI (`.github/workflows/blood.yml`) installs the pinned release archive, verifies its SHA-256,
runs `scripts/check`, then probes Metal with `scripts/render --allow-no-gpu`, because GitHub's
macOS runners may have no GPU. On a real Mac, `scripts/render` must write the PNG.
