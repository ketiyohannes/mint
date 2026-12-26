// What a performance scenario imports. A scenario is a file named <name>.perf.mjs under
// blood/app/perf/ or blood/packages/<package>/perf/, and blood/scripts/perf <name> runs it. It
// states each figure it reports once, with its unit, and the budget of those that have one:
//
//   import { scenario, startup, idleFootprint } from '../../scripts/lib/perf.mjs'
//   scenario({
//     title: 'the app with no classes, from process start to usable and at rest',
//     units: { usable: 'ms', idle: 'MiB' },
//     budget: { usable: 300, idle: 120 },
//     async run(t) {
//       const app = await t.launch()
//       const start = await startup(app, ['Next'])
//       return { usable: start.usable, idle: await idleFootprint(app, start) }
//     }
//   })
//
// The runner calls run() 5 times, one at a time, each with fresh test hosts that are ended when
// it returns. A title carries a registry id in brackets only when the scenario proves that part.
import { App, BLOOD_DIR, NoGpu, closeAll, nameOf } from './testhost.mjs'

export { App, BLOOD_DIR, NoGpu }

const registered = []
let loading = null

export function loadingFile(file) {
  loading = file
}

export const registeredScenarios = () => registered

const UNITS = ['ms', 'MiB', 'count']

export function scenario({ title, units, budget = {}, run, timeout } = {}) {
  if (typeof title !== 'string' || !title.trim()) throw new Error('a scenario needs a title')
  if (typeof run !== 'function') throw new Error('scenario ' + JSON.stringify(title) + ' needs a run function')
  if (!units || typeof units !== 'object' || !Object.keys(units).length) throw new Error('scenario ' + JSON.stringify(title) + ' needs units for what it reports')
  for (const [k, u] of Object.entries(units)) if (!UNITS.includes(u)) throw new Error('scenario ' + JSON.stringify(title) + ': unit of ' + k + ' must be one of ' + UNITS.join(', '))
  for (const [k, b] of Object.entries(budget)) {
    if (!(k in units)) throw new Error('scenario ' + JSON.stringify(title) + ' budgets ' + k + ', which has no unit')
    if (typeof b !== 'number' || !(b > 0)) throw new Error('scenario ' + JSON.stringify(title) + ': the budget of ' + k + ' must be a positive number')
  }
  registered.push({ title, units, budget, run, timeout, file: loading })
}

// What run() receives: launch() for test hosts, and log() for notes kept with the run.
export class Context {
  constructor() {
    this.apps = []
    this.notes = []
  }

  async launch(opts) {
    const app = new App(opts)
    this.apps.push(app)
    await app.ready
    return app
  }

  log(note) {
    this.notes.push(note)
  }

  async close() {
    await closeAll()
  }
}

const delay = (ms) => new Promise((r) => setTimeout(r, ms))

// Start-up as the test host recorded it (native/measure_mac.m): from the process start the kernel
// recorded to the first frame handed to Core Animation, and to the first frame whose accessibility
// tree names every one of `controls`. The guard's own constructor runs before main only in the
// test host, so its time is reported as guard and left out of first_frame and usable.
export async function startup(app, controls, ms = 15000) {
  const end = Date.now() + ms
  for (;;) {
    const s = await app.send('startup')
    if (!s.guard_between)
      throw new Error("the guard's constructor did not run between the two marks around it, so its time cannot be told apart; check the order of c_sources in packages/testhost/package.blood")
    const hit = s.frames.findIndex((f) => Array.isArray(f.names) && controls.every((c) => f.names.includes(c)))
    if (hit >= 0) {
      const guard = s.after_guard - s.before_guard
      const since = (t) => t - s.process_start - guard
      return {
        first_frame: since(s.frames[0].t),
        usable: since(s.frames[hit].t),
        guard,
        before_guard: s.before_guard - s.process_start,
        frames: hit + 1,
        ax_ms: s.ax_ms,
        usable_at: s.frames[hit].t
      }
    }
    if (Date.now() > end) {
      const last = s.frames.at(-1)
      throw new Error(
        'no frame named ' + controls.map((c) => JSON.stringify(c)).join(', ') + ' within ' + ms / 1000 + ' s; ' + s.frames.length + ' frame(s), the last naming: ' + JSON.stringify(last?.names ?? null)
      )
    }
    await delay(50)
  }
}

const MIB = 1024 * 1024

// Footprint of the whole process tree in MiB: the test host, its children and every WebKit
// helper WebKit reported for its web views, each counted once.
export async function footprint(app) {
  const m = await app.memory()
  return { mib: m.footprint / MIB, processes: m.processes.map((p) => ({ pid: p.pid, name: p.name, mib: Math.round((p.footprint / MIB) * 10) / 10 })) }
}

const median = (xs) => {
  const s = [...xs].sort((a, b) => a - b)
  const n = s.length
  return n % 2 ? s[(n - 1) / 2] : (s[n / 2 - 1] + s[n / 2]) / 2
}

// Footprint at rest, as the Electron baseline took it: `after` ms past the moment the app was
// usable (start.usable_at), then the median of `readings` readings `gap` ms apart.
export async function idleFootprint(app, start, { after = 10000, readings = 3, gap = 1000 } = {}) {
  const wait = start.usable_at + after - Date.now()
  if (wait > 0) await delay(wait)
  const got = []
  for (let i = 0; i < readings; i++) {
    if (i) await delay(gap)
    got.push(await footprint(app))
  }
  const mid = median(got.map((g) => g.mib))
  return { mib: mid, processes: got.find((g) => g.mib === mid)?.processes ?? got[0].processes }
}

export { median, nameOf }
