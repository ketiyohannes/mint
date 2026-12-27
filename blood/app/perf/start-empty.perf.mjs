// The app with no classes: from process start to the welcome tour's first frame and to the first
// frame a screen reader can use, then the footprint at rest. Plan section 3: 300 ms to usable and
// 120 MiB idle, where Electron takes 654 ms and 214 MB.
import { scenario, startup, idleFootprint } from '../../scripts/lib/perf.mjs'

scenario({
  title: 'the app with no classes, from process start to usable and at rest',
  units: { first_frame: 'ms', usable: 'ms', guard: 'ms', idle: 'MiB' },
  budget: { usable: 300, idle: 120 },
  async run(t) {
    const app = await t.launch()
    const start = await startup(app, ['Pick what to learn', 'Next'])
    const idle = await idleFootprint(app, start)
    t.log({ frames_to_usable: start.frames, before_guard_ms: Math.round(start.before_guard * 10) / 10, ax_ms: start.ax_ms })
    return { first_frame: start.first_frame, usable: start.usable, guard: start.guard, idle }
  }
})
