// The app's own window loop with a web view in it: the test host's `editing` mode starts the app
// with a note in the larger editor, as notes and chat will show one, so the editor's page is real
// and talks to the app.
import { test } from '../../scripts/lib/e2e.mjs'

const delay = (ms) => new Promise((r) => setTimeout(r, ms))
const near = (a, b) => ['x', 'y', 'w', 'h'].every((k) => Math.abs(a[k] - b[k]) <= 0.01)
const show = (r) => [r.x, r.y, r.w, r.h].map((v) => Math.round(v * 100) / 100).join(',')

// Whether Blood's own accessibility tree has a node at exactly `r`: the slot as Blood laid it out.
async function bloodHas(app, r) {
  const walk = (n) => near(n.frame, r) || (n.children ?? []).some(walk)
  return (await app.tree()).some((w) => w.nodes.length > 0 && walk(w.nodes[0]))
}

async function pollsOver(app, ms) {
  const a = (await app.polls()).polls
  await delay(ms)
  return (await app.polls()).polls - a
}

const opens = async (app, view) => JSON.parse(await app.page(view, 'JSON.stringify(window.__got)')).filter((m) => JSON.parse(m).type === 'open')

test("[F-032.9] Through the app's own window loop, a view follows its slot after each frame and a page message wakes a sleeping app", async (t) => {
  const app = await t.launch({ args: ['editing'] })
  const view = (ok) =>
    app.waitFor('the editor view', async () => {
      const [s, ...more] = (await app.slots()).slots
      return s && !more.length && ok(s) ? s : null
    })

  const first = await view((s) => !s.hidden && s.loads === 1)
  t.equal(first.url, 'mint-editor://app/index.html', 'the larger editor opened its view on the editor page')
  t.ok(near(first.web, first.frame) && (await bloodHas(app, first.web)), 'the view sits on the slot Blood laid out in the panel, at ' + show(first.web))
  const ready = await app.waitFor("the note's document in the page", async () => {
    const o = await opens(app, first.view)
    return o.length ? o : null
  })
  t.equal(ready.length, 1, "the page's ready brought the note to it once")
  t.equal(JSON.parse(ready[0]).title, 'First note', 'the document is the note shown')

  await app.click('Swap sides')
  const swapped = await view((s) => !s.hidden && s.web.x < first.web.x)
  t.ok(near(swapped.web, { ...first.web, x: 16 }) && (await bloodHas(app, swapped.web)), 'with the sides swapped the view moved with its slot, to ' + show(swapped.web))
  await app.click('Hide panel')
  await view((s) => s.hidden)
  t.pass('with the panel hidden the view is hidden')
  const label = (await app.nodes()).find((n) => n.role === 'AXButton' && /panel/i.test(n.name))
  await app.click(label)
  const back = await view((s) => !s.hidden)
  t.ok(near(back.web, swapped.web) && back.loads === 1, 'shown again on its slot, with the page it first loaded')

  await app.waitFor('the app to fall asleep', async () => (await pollsOver(app, 500)) === 0, 15000)
  const idle = await pollsOver(app, 2000)
  t.ok(idle <= 1, 'the app sleeps with the view open: ' + idle + ' polls in 2 s')
  const before = (await app.polls()).polls
  await app.page(back.view, '__say({ type: "ready" }), 0')
  const again = await app.waitFor('the app to answer the page', async () => {
    const o = await opens(app, back.view)
    return o.length === 2 ? o : null
  })
  const woke = (await app.polls()).polls - before
  t.ok(woke >= 1, "the page's message woke the sleeping app, which polled " + woke + ' times for it')
  t.equal(JSON.parse(again[1]).doc, JSON.parse(ready[0]).doc, 'and the app answered it, sending the note again')
  t.equal(await app.quit(), 0, 'the app quits by itself')
})
