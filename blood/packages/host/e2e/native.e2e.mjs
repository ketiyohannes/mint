// The live host's PDF pages, secure field, drops and native menus in a real Blood window the guard
// keeps hidden, on the test host's stage (packages/testhost/stage.blood). Its Native layout shows a
// PDF and the key field side by side; the stage opens them as a feature would and shows, as
// text, every event the host reports.
import fs from 'node:fs'
import path from 'node:path'
import { test } from '../../../scripts/lib/e2e.mjs'
import { filesHolding, systemLog, holds, liveObjects } from '../../../scripts/lib/leaks.mjs'

const FIXTURES = path.resolve(path.dirname(new URL(import.meta.url).pathname), '../fixtures')
const delay = (ms) => new Promise((r) => setTimeout(r, ms))
const show = (r) => [r.x, r.y, r.w, r.h].map((v) => Math.round(v * 100) / 100).join(',')
const middle = (f) => ({ x: f.x + f.w / 2, y: f.y + f.h / 2 })

// The stage with `file` from the fixtures, or `write` written, as tmp/doc.pdf in its home.
function stage(t, { file = 'book.pdf', write } = {}) {
  return t.launch({
    args: ['stage', '', 'tmp/doc.pdf'],
    prepare: (home) => {
      const to = path.join(home, 'tmp', 'doc.pdf')
      if (write !== undefined) fs.writeFileSync(to, write)
      else if (file) fs.copyFileSync(path.join(FIXTURES, file), to)
    }
  })
}

// What the stage's count or line `label` reads now.
async function reads(app, label) {
  const n = (await app.nodes()).find((x) => x.name === label || x.name.startsWith(label + ' '))
  return n ? n.name.slice(label.length).trim() : null
}

const shows = (app, label, value, ms) => app.waitFor(label + ' ' + value, async () => (await reads(app, label)) === String(value), ms)

// The host's views of class `cls` in a window, as the driver describes them.
async function natives(app, cls) {
  const out = []
  for (const s of (await app.slots()).slots) {
    const n = await app.send('native', { web: s.view })
    if (n.class === cls) out.push({ ...n, view: s.view })
  }
  return out
}

async function native(app, cls, ok = () => true, what = cls) {
  return app.waitFor(what, async () => {
    const [n] = await natives(app, cls)
    return n && ok(n) ? n : null
  })
}

const pdfOf = (app, ok, what) => native(app, 'MintPdfView', ok, what ?? 'the PDF view')
const fieldOf = (app, ok, what) => native(app, 'MintSecureField', ok, what ?? 'the key field')

async function pollsOver(app, ms) {
  const a = (await app.polls()).polls
  await delay(ms)
  return (await app.polls()).polls - a
}

const alive = (pid) => {
  try {
    process.kill(pid, 0)
    return true
  } catch (e) {
    return e.code !== 'ESRCH'
  }
}

test("a PDF's pages show in their slot: they scroll, go to a page, report the page read and copy their text", async (t) => {
  const app = await stage(t)
  await app.click('Native')
  await shows(app, 'Pdf', 'open')
  const pdf = await pdfOf(app, (n) => !n.hidden)
  const at = (await app.find('Name')).frame
  t.ok(Math.abs(pdf.frame.x - at.x) < 0.01 && pdf.frame.w === 400 && pdf.frame.h === 300, 'the PDF view sits on its 400 by 300 slot: ' + show(pdf.frame))
  t.equal([pdf.page, pdf.pages], [1, 5], 'it opens the five pages on page 1')
  await shows(app, 'Pdf page', 1)
  t.equal(await reads(app, 'Pdf reports'), '1', 'opening reported page 1 once')

  await app.click('Page 3')
  await shows(app, 'Pdf page', 3)
  t.equal((await pdfOf(app)).page, 3, 'going to page 3, counted from 1, shows page 3')

  await app.scroll(middle(pdf.frame), 0, -1500)
  const scrolled = await pdfOf(app, (n) => n.page > 3, 'the view to scroll past page 3')
  await shows(app, 'Pdf page', scrolled.page)
  t.pass('scrolling shows page ' + scrolled.page + ', and the host reported it')

  await app.click('Page 1')
  await shows(app, 'Pdf page', 1)
  const first = await pdfOf(app, (n) => n.page === 1 && n.links.length === 2)
  // PDFKit selects text by dragging through gesture recognizers, which AppKit feeds only in a
  // window that was ordered in; the test host's never is, so the text is selected from the menu.
  await app.click({ x: first.frame.x + first.frame.w / 2, y: first.frame.y + 8 })
  t.ok((await pdfOf(app, (n) => n.focused, 'the PDF view to take the keyboard')).focused, 'a click gives the PDF view the keyboard')
  t.equal((await app.send('action', { name: 'selectAll:' })).handled, true, 'select all is taken by the PDF view')
  const picked = await pdfOf(app, (n) => n.selection.length > 0, 'a selection')
  t.match(picked.selection, /Page one of five[\s\S]*Read the example site/, "selecting all takes the pages' text")
  t.equal((await app.send('action', { name: 'copy:' })).handled, true, 'copy is taken by the PDF view')
  t.match((await app.send('boards')).general, /Page one of five/, "the selection is copied to the app's private pasteboard as text")

  const before = Number(await reads(app, 'Shortcuts'))
  await app.key('b', ['cmd'])
  await shows(app, 'Shortcuts', before + 1)
  t.pass('the app takes its Cmd+B shortcut while the PDF view has the keyboard')
})

test("a PDF's links go nowhere by themselves", async (t) => {
  const app = await stage(t)
  await app.click('Native')
  const pdf = await pdfOf(app, (n) => !n.hidden && n.links.length === 2)
  const web = pdf.links.find((l) => l.url)
  const inner = pdf.links.find((l) => l.page)
  t.equal([web.url, inner.page], ['https://example.com/', 4], 'page 1 has a web link and a link to page 4')
  const blockedBefore = (await app.blocked()).total
  // A click on a link reaches PDFKit through gesture recognizers the test host cannot feed (see
  // the first test), so the driver has the view perform each link's action, as the click would.
  const done = [await app.send('pdf_link', { web: pdf.view, index: pdf.links.indexOf(web) }), await app.send('pdf_link', { web: pdf.view, index: pdf.links.indexOf(inner) })]
  t.equal(
    done.map((d) => d.action),
    ['PDFActionURL', 'PDFActionGoTo'],
    'the view performed the web link and the link to page 4'
  )
  await delay(500)
  const opened = (await app.blocked()).calls.slice(blockedBefore).filter((c) => /NSWorkspace|open/i.test(c.call))
  t.equal(opened, [], 'the web link asked nothing to open it')
  t.equal((await pdfOf(app)).page, 1, 'the link to page 4 left the view on page 1')
  t.equal(await reads(app, 'Pdf page'), '1', 'and no other page was reported')
})

test('a missing file, a locked PDF and a file that is not a PDF open nothing and say why', async (t) => {
  for (const [opts, want] of [
    [{ file: null }, 'PdfNotShown.Missing'],
    [{ file: 'locked.pdf' }, 'PdfNotShown.Password'],
    [{ write: 'This is plain text, not a PDF.\n' }, 'PdfNotShown.NotAPdf']
  ]) {
    const app = await stage(t, opts)
    await app.click('Native')
    await shows(app, 'Pdf', want)
    await fieldOf(app, (n) => !n.hidden)
    t.equal(await natives(app, 'MintPdfView'), [], want + ': no PDF view is open')
    await app.quit()
  }
})

const MARKER = 'sk-ant-api03-MARKER-9f3c1e7a'
const OTHER = 'zz-zzz-zzzzz-ZZZZZZ-00000000'

// FNV-1a of the UTF-8 bytes, as the stage's key_summary hashes what it took.
function summary(text) {
  const b = Buffer.from(text, 'utf8')
  let h = 0x811c9dc5
  for (const x of b) h = Math.imul(h ^ x, 0x01000193) >>> 0
  return b.length + ' bytes ' + h
}

test(
  'a key typed into the secure field reaches only take_typed, and no copy of it is left anywhere',
  async (t) => {
    const app = await stage(t)
    await app.click('Native')
    const field = await fieldOf(app, (n) => !n.hidden)
    await app.click(middle(field.frame))
    await fieldOf(app, (n) => n.editing, 'the field to take the keyboard')
    await app.type(MARKER)
    const typed = await fieldOf(app, (n) => n.length === MARKER.length, 'the key typed')
    t.equal([typed.allows_undo, typed.can_undo], [false, false], 'typing left nothing to undo')
    const marked = (await app.send('native', { web: typed.view, picture: true })).picture

    t.equal((await app.send('action', { name: 'selectAll:' })).handled, true, 'select all reaches the field')
    const menu = [await app.send('action', { name: 'copy:' }), await app.send('action', { name: 'cut:' })]
    t.equal(
      menu.map((r) => r.enabled),
      [false, false],
      'copy and cut are off in the Edit menu while the field has the keyboard'
    )
    await app.key('c', ['cmd'])
    await app.key('x', ['cmd'])
    await app.key('e', ['cmd'])
    const boards = await app.send('boards')
    t.ok(!holds(boards.general, MARKER) && !holds(boards.find, MARKER) && boards.general === '', 'copy and cut give nothing: the pasteboards hold ' + JSON.stringify([boards.general, boards.find]))
    t.equal((await fieldOf(app)).length, MARKER.length, 'cut took nothing out of the field')
    await app.send('action', { name: 'undo:' })
    await app.key('z', ['cmd'])
    t.equal((await fieldOf(app)).length, MARKER.length, 'undo changed nothing')

    await app.key('Enter')
    await shows(app, 'Entered', 1)
    t.pass('Return is reported, without the text')

    const ax = await fieldOf(app)
    t.ok(!ax.ax.some((s) => holds(s, MARKER)), "the field's accessibility texts hold no key: " + JSON.stringify(ax.ax))
    const everyNode = JSON.stringify(await app.tree())
    t.ok(!holds(everyNode, MARKER), "the window's accessibility tree holds no key")

    await app.click('Take key')
    await shows(app, 'Key', summary(MARKER))
    t.pass('take_typed gave the whole key: ' + summary(MARKER))
    t.equal((await fieldOf(app)).length, 0, 'taking the key emptied the field')
    await app.send('action', { name: 'undo:' })
    t.equal((await fieldOf(app)).length, 0, 'undo does not bring the key back')

    await app.click(middle(field.frame))
    await app.type(OTHER)
    await fieldOf(app, (n) => n.length === OTHER.length, 'another text of the same length')
    const other = (await app.send('native', { web: typed.view, picture: true })).picture
    t.ok(marked.w > 0 && marked.hash === other.hash, "a picture of the field's view tree is the same whatever it holds: " + marked.hash + ' and ' + other.hash)

    t.ok(!holds(await reads(app, 'Log'), MARKER), "no host event carried the key: the stage's log is " + JSON.stringify(await reads(app, 'Log')))
    await app.click('Close views')
    await app.waitFor('the field to close', async () => (await natives(app, 'MintSecureField')).length === 0)
    const home = app.home
    const code = await app.quit()
    t.equal(code, 0, 'the stage quit')
    const files = filesHolding(home, MARKER)
    t.equal(files.hits, [], 'no file in the home holds the key, of ' + files.read + ' read')
    t.ok(!holds(app.stdout, MARKER) && !holds(app.stderr, MARKER), 'stdout and stderr hold no key')
    const log = systemLog(app.pid)
    t.ok(log.ok && !holds(log.text, MARKER), "the system log holds no key from the test host's process (" + log.text.split('\n').length + ' lines)')
  },
  { timeout: 120 }
)

test('files, links and text dropped anywhere on the window reach mint with their point, and a web view never takes them', async (t) => {
  const app = await stage(t)
  const web = await app.waitFor('the first web view', async () => (await app.slots()).slots.find((s) => s.view === 1 && !s.hidden && s.loads >= 1))
  const name = await app.find('Name')
  const at = { x: Math.round(name.frame.x + 20), y: Math.round(name.frame.y + 10) }
  const file = path.join(app.home, 'tmp', 'week 1.pdf')
  const dir = path.join(app.home, 'tmp')

  let r = await app.send('drop', { ...at, files: [file, dir] })
  t.equal([r.target, r.performed], ['NSView', true], 'a drop over Blood reaches the window: ' + JSON.stringify(r))
  await shows(app, 'Drops', 1)
  const win = (await app.windows()).windows.find((w) => w.blood)
  const drop = await reads(app, 'Drop')
  t.match(
    drop,
    new RegExp('^\\d+ ' + at.x + ',' + at.y + ' file:' + file.replace(/[.*+?^${}()|[\]\\]/g, '\\$&') + ' file:' + dir.replace(/[.*+?^${}()|[\]\\]/g, '\\$&') + '$'),
    'files and folders arrive with the point in logical points'
  )
  t.ok(win, 'the window is a Blood window')

  r = await app.send('drop', { ...at, files: [file], links: ['https://example.com/a'] })
  await shows(app, 'Drops', 2)
  t.match(await reads(app, 'Drop'), / file:[^ ]+week 1\.pdf$/, 'with files, links are left out, as Electron does')

  r = await app.send('drop', { ...at, links: ['https://example.com/a', 'http://example.org/b', 'mailto:x@example.com', 'https://example.com/a'] })
  await shows(app, 'Drops', 3)
  t.match(await reads(app, 'Drop'), / link:https:\/\/example\.com\/a link:http:\/\/example\.org\/b$/, 'web links arrive once each, http and https only')

  r = await app.send('drop', { ...at, text: 'a note to keep' })
  await shows(app, 'Drops', 4)
  t.match(await reads(app, 'Drop'), / text:a note to keep$/, 'plain text arrives as text')

  r = await app.send('drop', { ...at, text: 'from inside', own: true })
  await delay(300)
  t.equal([r.operation, r.performed, await reads(app, 'Drops')], [0, false, '4'], 'a drag that starts in the app is not taken, as Electron ignores its own')

  const before = JSON.parse(await app.page(1, 'JSON.stringify({ marker: window.__marker, href: location.href })'))
  const over = middle(web.frame)
  r = await app.send('drop', { ...over, files: [file] })
  t.ok(r.hit !== 'NSView' && r.target === 'NSView' && r.performed, 'a drop over the web view passes it by and reaches the window: hit ' + r.hit + ', taken by ' + r.target)
  await shows(app, 'Drops', 5)
  t.match(await reads(app, 'Drop'), new RegExp('^\\d+ ' + Math.round(over.x) + ',' + Math.round(over.y) + ' file:'), 'it arrives with the point over the view')
  await delay(500)
  const after = JSON.parse(await app.page(1, 'JSON.stringify({ marker: window.__marker, href: location.href })'))
  const s = (await app.slots()).slots.find((x) => x.view === 1)
  t.equal([after, s.loads], [before, 1], 'the page did not navigate or reload')
})

test('a native menu opens at its point, picking an item answers it, and dismissing answers none', async (t) => {
  const app = await stage(t)
  for (const [pick, want] of [
    [2, 'picked 2'],
    [1, 'none'],
    [null, 'none']
  ]) {
    await app.send('menu_plan', { pick })
    await app.click('Native menu')
    await app.waitFor('the menu to answer', async () => (await app.send('menus')).menus.length > 0 && (await reads(app, 'Menu answer')) !== '')
    await shows(app, 'Menu answer', want)
    const shown = (await app.send('menus')).menus.at(-1)
    t.equal(
      [shown.x, shown.y, shown.view, shown.items.map((i) => i.title + (i.enabled ? '' : ' (off)'))],
      [120, 80, 'NSView', ['One', 'Two (off)', 'Three']],
      'the menu was asked to open at 120,80 of the window with its three items'
    )
    t.pass((pick === null ? 'dismissing' : 'picking item ' + pick) + ' answers ' + want)
    await app.send('menus')
    await app.click('Single')
  }
  t.equal((await app.windows()).onscreen, 0, 'no window of the test host was ever on screen')
})

test(
  'an idle stage with a PDF and the key field open sleeps, and closing them leaves no view and gives memory back',
  async (t) => {
    const app = await stage(t)
    await app.click('Native')
    await pdfOf(app, (n) => !n.hidden)
    const field = await fieldOf(app, (n) => !n.hidden)
    await app.click(middle(field.frame))
    await fieldOf(app, (n) => n.editing)
    await app.waitFor('the loop to settle', async () => (await pollsOver(app, 500)) === 0, 15000)
    const idle = await pollsOver(app, 3000)
    t.ok(idle <= 2, 'the loop polled ' + idle + ' times in 3 s with a PDF and the key field open, the field editing')
    t.log('polls in 3 s idle with a PDF and the key field open:', idle)

    // AppKit, Metal and WebKit give back what closed views held on timers of their own, and the
    // footprint swings by tens of MiB while they do, so it is read at its lowest over a while.
    const hostMib = async () => (await app.memory()).processes.find((p) => p.name === 'mint-testhost').footprint / 1048576
    const lowest = async (ms, enough = 0) => {
      let low = Infinity
      for (const end = Date.now() + ms; Date.now() < end && low > enough; await delay(500)) low = Math.min(low, await hostMib())
      return low
    }
    const cycle = async () => {
      await app.click('Close views')
      await app.waitFor('every view closed', async () => (await app.slots()).slots.length === 0)
      await app.click('Open views')
      await pdfOf(app, (n) => !n.hidden)
    }
    const KINDS = ['MintPdfPages', 'MintPdfView', 'PDFDocument', 'PDFPage', 'CGPDFDocument', 'MintSecure', 'MintSecureField', 'MintWeb', 'WKWebView', 'MintSlotView']
    const hostPid = (await app.memory()).processes.find((p) => p.name === 'mint-testhost').pid
    // PDFKit's rendering threads let go of a closed view and its document a moment after it
    // closes, so the objects are counted once only the open PDF view is left, or after 10 s.
    const counted = async () => {
      let r = liveObjects(hostPid, KINDS)
      for (let i = 0; i < 20 && r.ok && r.counts.MintPdfView > 1; i++) {
        await delay(500)
        r = liveObjects(hostPid, KINDS)
      }
      return r
    }
    for (let i = 0; i < 3; i++) await cycle()
    const open = await counted()
    t.ok(open.ok, 'heap read the test host: ' + (open.why ?? ''))
    const start = await lowest(6000)
    for (let i = 0; i < 20; i++) await cycle()
    const after = await counted()
    t.equal(after.counts, open.counts, 'after 20 more opens and closes, as many views, documents and pages are alive as after 3: ' + JSON.stringify(open.counts))
    const end = await lowest(15000, start + 32)
    t.log('footprint of the test host after 3 opens of the PDF: ' + start.toFixed(1) + ' MiB; after 20 more opens and closes: ' + end.toFixed(1) + ' MiB')
    t.ok(end - start <= 32, 'its footprint comes back within 32 MiB of where it was: ' + start.toFixed(1) + ' to ' + end.toFixed(1) + ' MiB')

    const pids = (await app.slots()).slots.map((s) => s.pid).filter((p) => p > 0)
    await app.click('Close views')
    await shows(app, 'Views', 0)
    t.equal((await app.slots()).slots, [], 'no view is left in the window')
    let left = liveObjects(hostPid, KINDS)
    for (let i = 0; i < 20 && Object.values(left.counts).some((n) => n > 0); i++) {
      await delay(500)
      left = liveObjects(hostPid, KINDS)
    }
    t.equal(left.counts, Object.fromEntries(KINDS.map((k) => [k, 0])), 'no view, document or page outlives its close')
    await app.waitFor('the web content processes to end', () => pids.every((p) => !alive(p)), 5000)
    const helpers = async () => (await app.memory()).processes.filter((p) => p.name !== 'mint-testhost').map((p) => p.name)
    await app.waitFor('the web content and networking processes to end', async () => (await helpers()).every((n) => n === 'com.apple.WebKit.GPU'), 15000)
    t.pass('the web content and networking processes ended')
    // WebKit ends its GPU process on a timer of its own once no page needs it: after 50 to 60 s
    // when this was written.
    const t0 = Date.now()
    await app.waitFor('the GPU process to end', async () => (await helpers()).length === 0, 90000)
    t.log('the GPU process ended ' + Math.round((Date.now() - t0) / 1000) + ' s after the others')
    t.equal(await helpers(), [], 'no helper process is left')
  },
  { timeout: 240 }
)

test(
  'the hang check leaves a page alone while its Web Inspector is open, and starts its clock again once it closes',
  async (t) => {
    const app = await t.launch({ args: ['stage'] })
    const editor = await app.waitFor('the editor loaded', async () => (await app.slots()).slots.find((s) => s.view === 1 && s.loads >= 1 && !s.hidden))
    await app.click({ x: editor.web.x + 60, y: editor.web.y + 20 })
    await app.waitFor('the editor to have the keyboard', async () => (await app.windows()).windows.some((w) => w.blood && w.responder === 'MintWebView'))
    await app.key('F12')
    await app.waitFor('the inspector to open', async () => (await app.inspector(1)).shown)
    // As a page stopped at a breakpoint would, the page answers nothing from here on.
    await app.page(1, 'setTimeout(() => { for (;;) {} }, 10), 0')
    await delay(14000)
    t.equal([await reads(app, 'Ended'), (await app.inspector(1)).shown], ['0', true], 'stuck for 14 s with its inspector open, the page was not ended')
    await app.key('F12')
    await app.waitFor('the inspector to close', async () => !(await app.inspector(1)).shown)
    const closed = Date.now()
    await app.waitFor('the stuck page to be ended', async () => (await reads(app, 'Ended')) === '1', 30000)
    const took = Date.now() - closed
    t.ok(took >= 9000, 'once the inspector closed, the page was ended ' + took + ' ms later, a full hang check after it')
  },
  { timeout: 90 }
)
