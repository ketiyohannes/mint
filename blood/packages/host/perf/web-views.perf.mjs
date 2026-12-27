// What each web view costs, on the test host's stage with its tiny pages: the stage starts with
// no view, then opens one, a second and a third, and the footprint of the whole process tree is
// read at rest after each. Plan, S02's budget: the first web view adds at most 40 MiB and each
// further one at most 18 MiB, where the embed spike measured 34 and 13.
import { scenario, footprint, median } from '../../../scripts/lib/perf.mjs'

const delay = (ms) => new Promise((r) => setTimeout(r, ms))

// The footprint at rest: the median of three readings a second apart, once `after` ms passed.
async function atRest(app, after = 3000) {
  await delay(after)
  const got = []
  for (let i = 0; i < 3; i++) {
    if (i) await delay(1000)
    got.push((await footprint(app)).mib)
  }
  return median(got)
}

// Waits until `n` views are in the window, shown or not, and the view showing `url` loaded.
async function loaded(app, n, url) {
  await app.waitFor(n + ' views open', async () => {
    const s = (await app.slots()).slots
    return s.length === n && s.some((x) => x.url === url && x.loads >= 1 && !x.hidden)
  })
}

const EDITOR = 'mint-editor://app/index.html'
const DIAGRAM = 'mint-diagram://app/index.html'

scenario({
  title: 'the stage opening its first, second and third web view',
  units: { base: 'MiB', first_view: 'MiB', second_view: 'MiB', third_view: 'MiB' },
  budget: { first_view: 40, second_view: 18, third_view: 18 },
  async run(t) {
    const app = await t.launch({ args: ['stage', '', '', 'closed'] })
    await app.waitFor('the stage', async () => (await app.nodes()).some((n) => n.name === 'One view'))
    // The Split layout has slots for the first two views, so the window's own drawing does not
    // change between readings; the third needs the Pair layout, which draws much the same.
    await app.click('Split')
    const base = await atRest(app)
    await app.click('One view')
    await loaded(app, 1, EDITOR)
    const one = await atRest(app)
    await app.click('Open views')
    await app.waitFor('2 views loaded', async () => (await app.slots()).slots.filter((x) => x.loads >= 1 && !x.hidden).length === 2)
    const two = await atRest(app)
    await app.click('Menu')
    await app.click('Add view')
    await loaded(app, 3, DIAGRAM)
    // A click beside the popover closes it, as a learner would.
    await app.click({ x: 600, y: 500 })
    await app.waitFor('the menu to close', async () => !(await app.nodes()).some((x) => x.name === 'Count again'))
    const three = await atRest(app)
    t.log({ base, one, two, three, processes: (await footprint(app)).processes })
    return { base, first_view: one - base, second_view: two - one, third_view: three - two }
  }
})
