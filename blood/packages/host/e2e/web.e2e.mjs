// The live host's web views in a real Blood window the guard keeps hidden, on the test host's
// stage (packages/testhost/stage.blood). These are the embed spike's 44 checks
// (~/.capy/work/mint-plan-3/embed/FINDINGS.md); each assertion starts with the spike's name for
// it. Two of them are not here:
//   layer.naive_insert_covers_overlay showed that adding a view on top of the window covers
//     Blood's popover. It was the defect that led to inserting below the overlay, which
//     layer.glue_insert_below_overlay checks; the host has no naive insert to check.
//   keys.cmd_b_in_web_default showed that a page takes Cmd+B when nothing forwards it. The host
//     forwards the app's chords now, so here a chord the app does not take (Cmd+J) must still
//     reach the page instead.
// The last tests check what the spike did not: what each kind's view may reach and say.
import { test } from '../../../scripts/lib/e2e.mjs'

const delay = (ms) => new Promise((r) => setTimeout(r, ms))
const EARLY = ['{"n":1}', '{"n":2}']
const SIZE = 0.01

const stage = (t) => t.launch({ args: ['stage'] })
const near = (a, b) => ['x', 'y', 'w', 'h'].every((k) => Math.abs(a[k] - b[k]) <= SIZE)
const show = (r) => [r.x, r.y, r.w, r.h].map((v) => Math.round(v * 100) / 100).join(',')
const inside = (p, r) => p.x > r.x && p.x < r.x + r.w && p.y > r.y && p.y < r.y + r.h
const middle = (n) => ({ x: n.frame.x + n.frame.w / 2, y: n.frame.y + n.frame.h / 2 })

const slotsOf = async (app) => (await app.slots()).slots
const slotOf = async (app, view) => (await slotsOf(app)).find((s) => s.view === view)

// The host's view `view` once `ok` holds for it.
function placed(app, view, what, ok = (s) => !s.hidden && s.loads >= 1) {
  return app.waitFor('view ' + view + ' ' + what, async () => {
    const s = await slotOf(app, view)
    return s && ok(s) ? s : null
  })
}

async function page(app, view) {
  return JSON.parse(
    await app.page(
      view,
      'JSON.stringify({ marker: window.__marker, got: window.__got, w: innerWidth, h: innerHeight, sizes: window.__sizes, seen: window.__seen, ' +
        "active: document.activeElement ? document.activeElement.id : '', value: document.getElementById('inp').value, " +
        'shown: document.visibilityState, handler: typeof (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.mint) })'
    )
  )
}

// View `view`'s page once it reads `w` by `h`, or as it is at the deadline: WebKit tells a page its
// new size a moment after its frame changes.
async function sized(app, view, w, h, ms = 5000) {
  const end = Date.now() + ms
  for (;;) {
    const p = await page(app, view)
    if ((p.w === w && p.h === h) || Date.now() > end) return p
    await delay(50)
  }
}

// Whether no size the page was ever laid out at, from its first script on, is larger than `w` by `h`.
const neverLarger = (p, w, h) => p.sizes.every((s) => s.split('x').every((n, i) => Number(n) <= [w, h][i]))

const counted = (app, label, n) => app.waitFor(label + ' ' + n, () => app.find(label + ' ' + n))

// What the stage's count `label` reads now.
async function count(app, label) {
  const n = (await app.nodes()).find((x) => x.name.startsWith(label + ' '))
  return Number(n.name.slice(label.length + 1))
}

// Where the stage lays out its body: below the bar, at the window's padding.
async function body(app) {
  const name = await app.find('Name')
  return { x: name.frame.x, y: name.frame.y + name.frame.h + 12 }
}

// Whether Blood's own accessibility tree has a node at exactly `r`: the slot as Blood laid it out.
async function bloodHas(app, r, window) {
  const tree = await app.tree(window)
  const walk = (n) => near(n.frame, r) || (n.children ?? []).some(walk)
  return tree.some((w) => w.nodes.length > 0 && walk(w.nodes[0]))
}

function orderOf(slots, window) {
  return slots.order.find((o) => o.window === window).subviews
}

test('a web view sits exactly on its slot, rounded, and its page has that size in the hidden window', async (t) => {
  const app = await stage(t)
  const a = await placed(app, 1, 'shown')
  const at = await body(app)
  const want = { x: at.x, y: at.y, w: 400, h: 300 }
  t.ok(near(a.web, want) && near(a.frame, want), 'place.single: the web view is at ' + show(a.web) + ', the slot at ' + show(want))
  t.ok(await bloodHas(app, a.web), "place.single: Blood's own tree has the slot at the web view's frame")
  const order = orderOf(await app.slots(), a.window)
  t.ok(order.indexOf('UiMetalView') < a.index, "place.single: the view is above Blood's view: " + order.join(' '))
  t.equal(a.web.x, (await app.find('Name')).frame.x, "place.single.x_is_padding: the view's left edge is the window's padding, as the field's is")
  const p = await sized(app, 1, 400, 300)
  t.equal([p.w, p.h], [400, 300], 'place.single.js: the page is 400 by 300')
  t.ok(neverLarger(p, 400, 300), 'place.single.first_size: the page was never laid out larger than its slot: ' + p.sizes.join(' '))
  t.equal([a.radius, a.masked, a.clips], [12, false, true], "place.radii: the view has the slot's 12 point corners")
  t.equal(p.shown, 'hidden', 'page.hidden_state: the page knows its window is not shown')
})

test('a view follows its slot through a resize, a split, a clip, an absence and a fade, and never reloads', async (t) => {
  const app = await stage(t)
  const first = await placed(app, 1, 'shown')
  const { marker } = await page(app, 1)
  const at = await body(app)
  const same = async (what, size, view = 1) => {
    const p = size ? await sized(app, view, ...size) : await page(app, view)
    const s = await slotOf(app, view)
    t.ok(p.marker === marker && s.loads === 1, what + ': the page is the one first loaded (' + s.loads + ' load)')
    return p
  }

  await app.click('Resize')
  const resized = await placed(app, 1, 'resized', (s) => s.web.w === 500)
  t.ok(near(resized.web, { x: at.x, y: at.y, w: 500, h: 200 }), 'place.resize: the view is ' + show(resized.web))
  const r = await same('place.resize.js_no_reload', [500, 200])
  t.equal([r.w, r.h], [500, 200], 'place.resize.js_no_reload: the page is 500 by 200')

  await app.click('Split')
  const b = await placed(app, 2, 'shown beside the first')
  const a = await placed(app, 1, 'split', (s) => s.web.h === 300 && s.web.w < 400)
  const half = (768 - 10) / 2
  t.ok(near(a.web, { x: at.x, y: at.y, w: half, h: 300 }) && near(b.web, { x: at.x + half + 10, y: at.y, w: half, h: 300 }), 'place.split: the two views are ' + show(a.web) + ' and ' + show(b.web))
  t.ok(near(a.frame, a.web) && (await bloodHas(app, a.web)), 'place.split.slot1_frames: the first view is on its slot')
  t.ok(near(b.frame, b.web) && (await bloodHas(app, b.web)), 'place.split.slot2_frames: the second view is on its slot')
  const pa = await same('place.split.js', [half, 300])
  const pb = await sized(app, 2, half, 300)
  t.equal([pa.w, pa.h, pb.w, pb.h], [half, 300, half, 300], "place.split.js: each page has its slot's size")
  t.ok(neverLarger(pb, half, 300), 'place.split.first_size: the second page was never laid out larger than its slot: ' + pb.sizes.join(' '))

  await app.click('Clip')
  const c = await placed(app, 1, 'clipped', (s) => s.frame.w === 200)
  t.ok(near(c.frame, { x: at.x, y: at.y, w: 200, h: 150 }) && near(c.web, { x: at.x, y: at.y, w: 400, h: 300 }), 'place.clip: the view shows ' + show(c.frame) + ' of ' + show(c.web))
  t.equal([c.clips, c.radius], [true, 12], 'place.clip: what is outside the clip is cut, and the corners stay')
  const pc = await same('place.clip.js_keeps_size', [400, 300])
  t.equal([pc.w, pc.h], [400, 300], 'place.clip.js_keeps_size: the clipped page keeps its 400 by 300')

  await app.click('Absent')
  const gone = await placed(app, 1, 'hidden', (s) => s.hidden)
  t.ok(gone.hidden && gone.window === first.window, 'place.hide_when_absent: a view whose slot is not drawn is hidden and stays in its window')
  await placed(app, 2, 'alone')

  await app.click('Single')
  const back = await placed(app, 1, 'shown again', (s) => !s.hidden && s.web.w === 400)
  t.ok(near(back.web, { x: at.x, y: at.y, w: 400, h: 300 }), 'place.show_again: the view is back at ' + show(back.web))
  await same('place.show_again.no_reload')

  await app.click('Faded')
  const faded = await placed(app, 1, 'faded', (s) => s.hidden)
  t.ok(faded.hidden, 'place.opacity0_hidden: a slot drawn with no opacity hides its view')
})

test('a view moves to a second window and back without reloading, and outlives a window closing around it', async (t) => {
  const app = await stage(t)
  const first = await placed(app, 1, 'shown')
  const { marker } = await page(app, 1)
  const kept = async (what) => {
    const p = await page(app, 1)
    t.ok(p.marker === marker && (await slotOf(app, 1)).loads === 1, what + ': the page is the one first loaded')
  }

  await app.click('Moved')
  const moved = await placed(app, 1, 'in the second window', (s) => !s.hidden && s.window !== first.window)
  const second = (await app.windows()).windows.find((w) => w.blood && w.number === moved.window)
  t.ok(second && second.title === 'Stage 2', 'move.to_second_window: the view is in the window ' + (second?.title ?? 'none'))
  t.ok(moved.web.w === 300 && moved.web.h === 200 && (await bloodHas(app, moved.web, moved.window)), 'move.to_second_window: on its slot there, at ' + show(moved.web))
  await kept('move.to_second.no_reload')

  await app.click('Single')
  const back = await placed(app, 1, 'back in the first window', (s) => !s.hidden && s.window === first.window)
  t.ok(near(back.web, first.web), 'move.back_to_main: the view is back at ' + show(back.web))
  await kept('move.back.no_reload')
  t.equal(back.parents, 3, 'move.reparent_count: the view was put in a window three times, never made again')

  await app.click('Moved')
  await placed(app, 1, 'in the second window again', (s) => !s.hidden && s.window !== first.window)
  await app.click('Second window', { role: 'AXButton' })
  await app.waitFor('the second window to close', async () => (await app.windows()).windows.filter((w) => w.blood).length === 1)
  t.equal(await slotOf(app, 1), undefined, 'close.detached_before_window_close: the view left the window before it closed')
  t.equal(await count(app, 'Views'), 2, 'close.detached_before_window_close: and is still open')
  await app.click('Single')
  await placed(app, 1, 'shown after the window closed', (s) => !s.hidden && s.window === first.window)
  await kept('close.view_survives_window_close')
})

test("Blood's popover sits over a web view, takes the clicks there, and a view added under it stays under it", async (t) => {
  const app = await stage(t)
  const a = await placed(app, 1, 'shown')
  const pressed = async () => (await page(app, 1)).seen.mousedown

  await app.click('Menu')
  const item = await app.waitFor('the popover', () => app.find('Count again'))
  const slots = await app.slots()
  const order = orderOf(slots, a.window)
  const mine = slots.slots.find((s) => s.view === 1).index
  t.ok(order.indexOf('UiMetalView') < mine && mine < order.indexOf('UiOverlayMetalView'), 'layer.overlay_view_above_webview: ' + order.join(' '))
  const at = middle(item)
  const hit = await app.hit(at)
  t.ok(inside(at, a.web) && hit.class === 'UiOverlayMetalView', 'layer.hittest_point_over_both: the item at ' + at.x + ',' + at.y + ' is over the view, and a click there finds ' + hit.class)

  const before = await pressed()
  await app.click(item)
  await counted(app, 'Menu clicks', 1)
  t.equal(await pressed(), before, 'layer.click_goes_to_overlay: the popover took the click and the page saw no press')

  await app.click('Add view')
  const c = await placed(app, 3, 'added under the popover', (s) => s.placed >= 1)
  const now = await app.slots()
  const o = orderOf(now, a.window)
  t.ok(o.indexOf('UiMetalView') < c.index && c.index < o.indexOf('UiOverlayMetalView'), 'layer.glue_insert_below_overlay: the new view went in below the popover at once: ' + o.join(' '))

  const outside = { x: a.web.x + 300, y: a.web.y + 200 }
  t.ok(inside(outside, a.web) && (await app.hit(outside)).class === 'UiOverlayMetalView', 'layer.backdrop_blocks_webview: the popover covers the view around itself')
  await app.click(outside)
  await counted(app, 'Dismissals', 1)
  t.equal(await pressed(), before, 'layer.backdrop_blocks_webview: a click beside the popover closed it, and the page saw no press')
  await app.waitFor('the overlay view to go', async () => !orderOf(await app.slots(), a.window).includes('UiOverlayMetalView'))
  const after = await slotOf(app, 1)
  t.ok(!after.hidden, 'layer.overlay_view_removed_after_close: with the popover closed Blood removed its overlay view, and the web view still shows')
})

test('clicks, keys, right clicks and input method text reach the web view or Blood, whichever has focus, and app shortcuts reach Blood from both', async (t) => {
  const app = await stage(t)
  const a = await placed(app, 1, 'shown')
  const responder = async () => (await app.windows()).windows.find((w) => w.number === a.window).responder

  await app.click({ x: a.web.x + 30, y: a.web.y + 20 })
  const focused = await app.waitFor('the click in the page', async () => {
    const p = await page(app, 1)
    return p.seen.click >= 1 ? p : null
  })
  t.ok(
    focused.active === 'inp' && focused.seen.mousedown === 1 && focused.seen.click === 1 && (await responder()) === 'MintWebView',
    'focus.click_web_input(virtual-key): one press and click reached the page, whose input has the keyboard'
  )
  t.equal(await count(app, 'Clicks'), 0, 'focus.click_web_input(virtual-key): Blood saw no click')

  await app.type('xy')
  const typed = await app.waitFor('the typing in the page', async () => {
    const p = await page(app, 1)
    return p.value === 'xy' ? p : null
  })
  t.equal((await app.find('Name')).value ?? '', '', 'keys.typed_into_web_input: the page input has "xy" and the Blood field nothing')

  await app.key('b', ['cmd'])
  await counted(app, 'Shortcuts', 1)
  t.ok(!(await page(app, 1)).seen.keys.includes('M-b'), "keys.cmd_b_forwarded_to_blood: the app's Cmd+B reached Blood from the page, and the page never saw it")
  await app.key('j', ['cmd'])
  await app.waitFor('Cmd+J in the page', async () => (await page(app, 1)).seen.keys.includes('M-j'))
  t.equal(await count(app, 'Shortcuts'), 1, 'keys.cmd_b_in_web_default: a chord the app does not take reaches the page, and Blood takes nothing')

  const menus = typed.seen.contextmenu
  await app.rightClick({ x: a.web.x + 200, y: a.web.y + 150 })
  await app.waitFor('the right click in the page', async () => (await page(app, 1)).seen.contextmenu === menus + 1)
  t.pass('mouse.right_click_reaches_web: the page got its context menu event')
  await app.rightClick('Click')
  await app.click('Click')
  await counted(app, 'Clicks', 1)
  t.pass('mouse.right_click_on_blood_dropped: a right click on a Blood button is not a click; only the left click after it counted')

  await app.click('Name')
  await app.waitFor('Blood to take the keyboard', async () => (await responder()) === 'UiMetalView')
  t.pass('focus.click_blood_field_takes_focus_back: a click on the field gave the keyboard back to Blood')
  await app.type('hi')
  await app.waitFor('the typing in the field', async () => (await app.find('Name')).value === 'hi')
  t.equal((await page(app, 1)).value, 'xy', 'keys.typed_into_blood_field: the field has "hi" and the page input still "xy"')

  const ime = await app.ime('にほ', '日本')
  await app.waitFor('the committed text', async () => (await app.find('Name')).value === 'hi日本')
  t.ok(ime.marked && !ime.after, 'ime.marked_then_commit_in_blood_field: the field held marked text, then took the committed text in its place')

  await app.key('b', ['cmd'])
  await counted(app, 'Shortcuts', 2)
  t.pass('keys.cmd_b_with_blood_focus: Cmd+B reached Blood with the field focused')
})

// Polls since `from`, over `ms`.
async function pollsOver(app, ms) {
  const a = (await app.polls()).polls
  await delay(ms)
  return (await app.polls()).polls - a
}

test('the loop sleeps with web views open, talking to a page does not wake it, and a page message does', async (t) => {
  const app = await stage(t)
  await placed(app, 1, 'shown')
  await counted(app, 'Messages', 2)
  await app.waitFor('the loop to settle', async () => (await pollsOver(app, 500)) === 0, 15000)
  const idle = await pollsOver(app, 3000)
  t.ok(idle <= 2, 'bridge.idle_and_control_no_wake: the loop polled ' + idle + ' times in 3 s with two views open')
  const before = (await app.polls()).polls
  t.equal(await app.page(1, '1 + 1'), 2, 'bridge.idle_and_control_no_wake: the page answered')
  await delay(500)
  t.equal((await app.polls()).polls - before, 0, 'bridge.idle_and_control_no_wake: running script in the page and its answer did not wake the loop')

  const took = []
  for (let i = 1; i <= 10; i++) {
    const n = await count(app, 'Messages')
    const was = (await app.polls()).polls
    const start = Date.now()
    await app.page(1, '__say({ type: "ping", n: ' + i + ' }), 0')
    await app.waitFor('message ' + i, () => app.find('Last {"type":"ping","n":' + i + '}'), 2000)
    took.push(Date.now() - start)
    t.equal(await count(app, 'Messages'), n + 1, 'bridge.message_wakes_blood_loop: message ' + i + ' reached the app once')
    const polled = (await app.polls()).polls - was
    t.ok(polled >= 1 && polled <= 8, 'bridge.message_wakes_blood_loop: it woke the sleeping loop, which polled ' + polled + ' times for it')
  }
  t.log('page message to shown in the app, ms:', took)
})

const alive = (pid) => {
  try {
    process.kill(pid, 0)
    return true
  } catch (e) {
    return e.code !== 'ESRCH'
  }
}

test('destroying the views ends their web content processes, and opening them again loads fresh pages', async (t) => {
  const app = await stage(t)
  await app.click('Split')
  await placed(app, 1, 'shown')
  await placed(app, 2, 'shown')
  const pids = (await slotsOf(app)).map((s) => s.pid)
  t.ok(pids.length === 2 && pids.every((p) => p > 0 && alive(p)), 'teardown.webcontent_exits: each view has its own web content process: ' + pids.join(', '))
  await app.click('Close views')
  await counted(app, 'Views', 0)
  t.equal(await slotsOf(app), [], 'teardown.webcontent_exits: no view is left in the window')
  await app.waitFor('the web content processes to end', () => pids.every((p) => !alive(p)), 5000)
  t.pass('teardown.webcontent_exits: both web content processes ended')

  await app.click('Open views')
  await counted(app, 'Views', 2)
  const views = await app.waitFor('the new views', async () => {
    const s = await slotsOf(app)
    return s.length === 2 && s.every((x) => !x.hidden && x.loads === 1) ? s : null
  })
  for (const s of views) t.equal((await page(app, s.view)).got, EARLY, 'view ' + s.view + ' opened again and its new page got what was sent before it loaded, once')
})

test('what the app sends a view before its page loads reaches the page once, in order', async (t) => {
  const app = await stage(t)
  await app.click('Split')
  for (const v of [1, 2]) {
    await placed(app, v, 'shown')
    t.equal((await page(app, v)).got, EARLY, 'view ' + v + ' got the two early messages once, in order')
  }
  await app.page(1, '__say({ type: "late" }), 0')
  await app.waitFor('the page to say so', () => app.find('Last {"type":"late"}'))
  t.equal((await page(app, 1)).got, EARLY, 'nothing was sent again once the page had loaded')
})

// Runs `code` (a promise) in view `view`'s page and answers its value.
async function settle(app, view, code) {
  const key = '__r' + Math.random().toString(36).slice(2)
  await app.page(view, `window.${key} = null; Promise.resolve().then(() => ${code}).then((v) => (window.${key} = { v }), (e) => (window.${key} = { e: String(e) })), 0`)
  return app.waitFor('the page to answer ' + code, async () => {
    const r = await app.page(view, `JSON.stringify(window.${key})`)
    return r && r !== 'null' ? JSON.parse(r) : null
  })
}

test("each kind's pages come from its own scheme and folder, and only what the path rules allow", async (t) => {
  const app = await stage(t)
  const a = await placed(app, 1, 'shown')
  t.equal(a.url, 'mint-editor://app/index.html', "the editor's page comes from the editor's scheme")
  const status = (url) => settle(app, 1, `fetch(${JSON.stringify(url)}).then((r) => r.status)`)
  t.equal((await status('page.js')).v, 200, "the editor's own script is served")
  t.equal((await status('mint-editor://app/diagram/page.js')).v, 404, "the diagram's script is not in the editor's folder")
  t.equal((await status('mint-editor://app/../diagram/page.js')).v, 404, 'a path that climbs out of the folder finds nothing')
  t.equal((await status('mint-editor://app/.hidden.js')).v, 404, 'a hidden file is never served')
  t.equal((await status('mint-editor://app/runtime.wasm')).v, 404, 'runtime data is served only from pyodide/')
  // As src/main/diagramProtocol.ts: the path is read decoded, so an encoded slash is a slash; then
  // a dot segment, a backslash, a NUL or a broken escape is refused, however it was encoded.
  t.equal((await status('mint-editor://app/sub/page.js')).v, 200, 'a file in a folder of its own is served')
  t.equal((await status('mint-editor://app/sub%2fpage.js')).v, 200, 'an encoded slash is a slash, as in Electron')
  for (const bad of [
    '..%2fdiagram/page.js',
    'sub%2f..%2f..%2fdiagram%2fpage.js',
    '%2e%2e/diagram/page.js',
    '%2E%2E/%2E%2E/diagram/page.js',
    'sub%5cpage.js',
    '..%5cpage.js',
    'page.js%00.js',
    '%00page.js',
    'sub/page.js%00',
    '%E0%A4%A.js',
    'sub%2f.hidden.js'
  ]) {
    const r = await status('mint-editor://app/' + bad)
    t.ok(r.e || r.v === 404, bad + ' is refused: ' + JSON.stringify(r))
  }
  const other = await status('mint-editor://other/page.js')
  t.ok(other.e || other.v === 404, 'nothing is served from another host: ' + JSON.stringify(other))
  t.ok((await settle(app, 1, "fetch('mint-diagram://app/page.js').then((r) => r.status)")).e, "another kind's scheme does not exist in an editor's view")

  await app.click('Menu')
  await app.click('Add view')
  const c = await placed(app, 3, 'shown')
  t.equal(c.url, 'mint-diagram://app/index.html', "the diagram's page comes from the diagram's scheme")
})

test("an editor's page talks to mint in its own world; a diagram's page has no handler and reaches mint only through the relay, with what it posted itself", async (t) => {
  const app = await stage(t)
  await placed(app, 1, 'shown')
  t.equal((await page(app, 1)).handler, 'object', "the editor's page has mint's handler")

  await app.click('Menu')
  await app.click('Add view')
  await placed(app, 3, 'shown')
  await app.click({ x: 780, y: 580 })
  const d = await page(app, 3)
  t.equal(d.handler, 'undefined', "the diagram's page cannot see mint's handler")
  t.equal(d.got, EARLY, "what mint sent from the relay's world reached the diagram's page once, in order")

  await app.waitFor("the diagram's ready", () => app.find('Last {"type":"ready"}'))
  const n = await count(app, 'Messages')
  await app.page(3, "dispatchEvent(new MessageEvent('message', { data: { type: 'forged' } })), __say({ type: 'after' }), 0")
  await app.waitFor('the posted message', () => app.find('Last {"type":"after"}'))
  t.equal(await count(app, 'Messages'), n + 1, 'the relay passed what the page posted and dropped the event it made up')
})
