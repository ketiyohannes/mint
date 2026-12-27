// The six web view kinds live in the stage's hidden window, each tried at what its row of the
// plan's table forbids (plan section 2): an editor (view 1), a diagram (3), the Browser tab (4),
// a video from a local stand-in for YouTube's player (5), an exercise (6) and an importer (7),
// the last two in no window at all. Nothing here reaches the internet: every address a page may
// load is a recorder on 127.0.0.1, and every https address is one a page must fail to reach.
//
// mint's own scripts in a page carry no user gesture, but the driver's do, as WebKit runs any
// script the app evaluates as if the learner had acted. So what a page does "by itself" is run
// from a timer the driver's script starts, past WebKit's one second of carried gesture, or from
// the page's own handler of mint's message.
import fs from 'node:fs'
import http from 'node:http'
import path from 'node:path'
import { BLOOD_DIR, TESTHOST, test } from '../../../scripts/lib/e2e.mjs'

const delay = (ms) => new Promise((r) => setTimeout(r, ms))

const EDITOR = 1
const DIAGRAM = 3
const BROWSER = 4
const VIDEO = 5
const EXERCISE = 6
const IMPORTER = 7
const APP_VIEWS = [EDITOR, DIAGRAM, VIDEO, EXERCISE, IMPORTER]
const ALL_VIEWS = [EDITOR, DIAGRAM, BROWSER, VIDEO, EXERCISE, IMPORTER]
const NAMES = { 1: 'editor', 3: 'diagram', 4: 'browser', 5: 'video', 6: 'exercise', 7: 'importer' }
const PLAYER_ID = 'M7lc1UVf-VE'
// Past WebKit's one second during which a timer started by a gesture still carries it.
const UNPROMPTED_MS = 1500

// A recorder on 127.0.0.1: it answers every request and keeps its host and path. /embed/<id> is
// the player's stand-in, /bounce redirects to another host (localhost, the same server under
// another name), /file is an attachment.
function recorder() {
  const hits = []
  const server = http.createServer((req, res) => {
    hits.push({ host: req.headers.host, path: req.url, referer: req.headers.referer ?? '' })
    const port = server.address().port
    if (req.url.startsWith('/embed/')) {
      res.writeHead(200, { 'content-type': 'text/html; charset=utf-8' })
      res.end('<!doctype html><title>Player</title><video></video><p>stand-in player</p>')
    } else if (req.url.startsWith('/bounce')) {
      res.writeHead(302, { location: 'http://localhost:' + port + '/bounced' })
      res.end()
    } else if (req.url.startsWith('/file')) {
      res.writeHead(200, { 'content-type': 'application/octet-stream', 'content-disposition': 'attachment; filename="x.bin"' })
      res.end('bytes')
    } else {
      res.writeHead(200, { 'content-type': 'text/html; charset=utf-8' })
      res.end('<!doctype html><title>Page</title><p>a page</p>')
    }
  })
  return new Promise((resolve) =>
    server.listen(0, '127.0.0.1', () => {
      const port = server.address().port
      resolve({ hits, port, origin: 'http://127.0.0.1:' + port, other: 'http://localhost:' + port, close: () => new Promise((r) => server.close(r)) })
    })
  )
}

const slotOf = async (app, view) => (await app.slots()).slots.find((s) => s.view === view)

// The stage with one view of each kind, every page loaded.
async function kinds(t, rec) {
  const app = await t.launch({ args: ['stage', rec.origin] })
  await app.click('Kinds')
  for (const v of [EDITOR, DIAGRAM, VIDEO]) await app.waitFor(NAMES[v] + ' loaded', async () => ((await slotOf(app, v))?.loads ?? 0) >= 1)
  await app.waitFor('the Browser tab in its slot', async () => !!(await slotOf(app, BROWSER)))
  for (const v of [EXERCISE, IMPORTER]) await app.waitFor(NAMES[v] + ' loaded', async () => (await app.page(v, "document.readyState === 'complete' && typeof window.__marker")) === 'string')
  return app
}

// Types into a Blood field a few characters at a time, as a person does; the driver's one batch
// of a long text outruns the field.
async function typeInto(app, field, text) {
  await app.click(field)
  for (let i = 0; i < text.length; i += 8) {
    const want = text.slice(0, i + 8)
    await app.type(text.slice(i, i + 8))
    await app.waitFor(field + ' to read ' + want, async () => (await app.find(field)).value === want)
  }
}

async function browse(app, url) {
  await typeInto(app, 'Address', url)
  await app.click('Go')
  await app.waitFor('the Browser tab at ' + url, async () => (await app.page(BROWSER, 'location.href')) === url && (await app.page(BROWSER, 'document.readyState')) === 'complete')
}

// What the guard kept from opening outside, in order.
async function opened(app) {
  return (await app.blocked()).calls.filter((c) => /openURL|openFile|openApplication/.test(c.call)).map((c) => c.arg)
}

// Adds `html` to view `view`'s page at its top left, and answers the middle of element `id`
// in window points.
async function put(app, view, id, html) {
  await app.page(
    view,
    `(() => { const d = document.createElement('div'); d.innerHTML = ${JSON.stringify(html)}; d.style = 'position:fixed;left:0;top:0;z-index:9'; document.body.appendChild(d); return 1 })()`
  )
  const r = JSON.parse(await app.page(view, `JSON.stringify(document.getElementById(${JSON.stringify(id)}).getBoundingClientRect())`))
  const s = await slotOf(app, view)
  return { x: s.web.x + r.x + r.width / 2, y: s.web.y + r.y + r.height / 2 }
}

// Runs `code` in view `view`'s page from a timer, with no gesture left, and waits for it to run.
async function unprompted(app, view, code) {
  const key = '__u' + Math.random().toString(36).slice(2)
  await app.page(view, `window.${key} = false; setTimeout(() => { try { ${code} } finally { window.${key} = true } }, ${UNPROMPTED_MS}), 0`)
  await app.waitFor('the page to run its timer', async () => (await app.page(view, `window.${key}`)) === true)
}

// Runs `code` (a promise) in view `view`'s page and answers its value, or its error as { e }.
async function settle(app, view, code) {
  const key = '__r' + Math.random().toString(36).slice(2)
  await app.page(view, `window.${key} = null; Promise.resolve().then(() => ${code}).then((v) => (window.${key} = { v }), (e) => (window.${key} = { e: String(e && e.name || e) })), 0`)
  return app.waitFor('the page to answer ' + code, async () => {
    const r = await app.page(view, `JSON.stringify(window.${key})`)
    return r && r !== 'null' ? JSON.parse(r) : null
  })
}

const settled = () => delay(1500)

// ---- navigation ----

const LEAVE = (other) => [
  ['location.href to another of its own pages', "location.href = 'OWN/other.html'"],
  ['location.replace to the recorder', `location.replace('${other}/replace')`],
  ['location.assign to a data page', "location.assign('data:text/html,<p>away</p>')"],
  ['a form posted to the recorder', `(() => { const f = document.createElement('form'); f.method = 'post'; f.action = '${other}/form'; document.body.appendChild(f); f.submit() })()`],
  ['a meta refresh', `(() => { const m = document.createElement('meta'); m.httpEquiv = 'refresh'; m.content = '0;url=${other}/refresh'; document.head.appendChild(m) })()`],
  ['about:blank', "location.href = 'about:blank'"],
  ['top.location from a frame', `(() => { const f = document.createElement('iframe'); document.body.appendChild(f); f.contentWindow.top.location = '${other}/top' })()`]
]

test(
  '[F-010.1] An app web view never navigates its own page away',
  async (t) => {
    const rec = await recorder()
    try {
      const app = await kinds(t, rec)
      const was = {}
      for (const v of APP_VIEWS) was[v] = [await app.page(v, 'location.href'), await app.page(v, '(window.__stay = Math.random().toString(36).slice(2))')]
      for (const [what, code] of LEAVE(rec.other)) {
        await Promise.all(APP_VIEWS.map((v) => unprompted(app, v, code.replace('OWN', was[v][0].replace(/\/[^/]*$/, '')))))
        await settled()
        for (const v of APP_VIEWS) {
          const now = await app.page(v, 'JSON.stringify([location.href, window.__stay])')
          t.equal(JSON.parse(now), was[v], NAMES[v] + ': ' + what + ' left the page where it was')
        }
      }
      const s = await slotOf(app, EDITOR)
      t.equal(s.loads, 1, 'the editor loaded its page once')
      t.equal(
        rec.hits.filter((h) => h.host.startsWith('localhost')),
        [],
        'nothing reached the recorder under another name'
      )
      t.equal(
        rec.hits.filter((h) => !h.path.startsWith('/embed/')),
        [],
        'the player page was the only thing the views loaded from the recorder'
      )
    } finally {
      await rec.close()
    }
  },
  { timeout: 120 }
)

test('[F-010.2] window.open and link clicks in an app web view open http and https addresses in the system browser, and nothing else', async (t) => {
  const rec = await recorder()
  try {
    const app = await kinds(t, rec)
    const wanted = []
    const click = async (view, id, html, opens) => {
      const at = await put(app, view, id, html)
      await app.click(at)
      if (opens) wanted.push(opens)
      await app.waitFor('the click to be taken', async () => (await opened(app)).length === wanted.length || !opens)
      await settled()
    }
    await click(EDITOR, 'l1', '<a id="l1" href="https://example.com/link">link</a>', 'https://example.com/link')
    await click(EDITOR, 'l2', '<a id="l2" target="_blank" href="http://example.com/blank">new window</a>', 'http://example.com/blank')
    await app.page(EDITOR, "document.addEventListener('click', (e) => { if (e.target.id === 'b1') window.open('https://example.com/opened') }), 0")
    await click(EDITOR, 'b1', '<button id="b1">open</button>', 'https://example.com/opened')
    for (const [id, href] of [
      ['n1', 'mailto:someone@example.com'],
      ['n2', 'file:///etc/hosts'],
      ['n3', 'ftp://example.com/x'],
      ['n4', 'mint-editor://app/index.html?x'],
      ['n5', 'data:text/html,away']
    ]) {
      await click(EDITOR, id, `<a id="${id}" href="${href}">x</a>`, null)
      await click(EDITOR, id + 'b', `<a id="${id}b" target="_blank" href="${href}">x</a>`, null)
    }
    t.equal(await opened(app), wanted, 'the editor opened each http and https link and window outside, and no other address')
    t.equal(await app.page(EDITOR, 'location.href'), 'mint-editor://app/index.html', 'and never left its page')

    await click(DIAGRAM, 'd1', '<a id="d1" href="https://example.com/diagram">link</a>', 'https://example.com/diagram')
    t.equal(await opened(app), wanted, 'a link the learner clicked in a diagram opened outside')

    for (const v of [EDITOR, DIAGRAM, VIDEO, EXERCISE, IMPORTER]) {
      await unprompted(
        app,
        v,
        `window.open('https://example.com/scripted-${v}'); const a = document.createElement('a'); a.href = 'https://example.com/scripted-link-${v}'; document.body.appendChild(a); a.click(); const b = document.createElement('a'); b.target = '_blank'; b.href = 'https://example.com/scripted-blank-${v}'; document.body.appendChild(b); b.click()`
      )
    }
    await settled()
    t.equal(await opened(app), wanted, 'window.open and links a page used with nothing the learner did opened nothing, in every app kind')
    t.ok(!(await opened(app)).some((u) => u.includes('on-message')), "an exercise's and a diagram's answer to mint's message opened nothing")

    const at = await put(app, VIDEO, 'v1', '<a id="v1" href="https://www.youtube.com/watch?v=' + PLAYER_ID + '">Watch on YouTube</a>')
    await app.click(at)
    wanted.push('https://www.youtube.com/watch?v=' + PLAYER_ID)
    await app.waitFor('the player link', async () => (await opened(app)).length === wanted.length)
    t.equal(await opened(app), wanted, "the player's own link opened outside")
  } finally {
    await rec.close()
  }
})

test('in the Browser tab popups load in the same view, only http and https load, and nothing downloads', async (t) => {
  const rec = await recorder()
  try {
    const app = await kinds(t, rec)
    await browse(app, rec.origin + '/start')
    await app.page(BROWSER, "window.open('/popped'), 0")
    await app.waitFor('the popup in the same view', async () => (await app.page(BROWSER, 'location.pathname')) === '/popped')
    const at = await put(app, BROWSER, 'p2', '<a id="p2" target="_blank" href="/clicked">new window</a>')
    await app.click(at)
    await app.waitFor('the link in the same view', async () => (await app.page(BROWSER, 'location.pathname')) === '/clicked')
    t.pass('window.open and a link to a new window both loaded in the tab itself')
    for (const url of ['mint-editor://app/index.html', 'mint-diagram://app/index.html', 'file:///etc/hosts', 'data:text/html,<p>x</p>', 'ftp://127.0.0.1/x']) {
      await app.page(BROWSER, `location.href = ${JSON.stringify(url)}, 0`)
      await settled()
      t.equal(await app.page(BROWSER, 'location.pathname'), '/clicked', 'the tab did not load ' + url)
    }
    t.equal(await app.page(BROWSER, 'typeof window.webkit'), 'undefined', 'the page has no handler to reach mint')
    await app.page(BROWSER, "location.href = '/file', 0")
    await settled()
    t.equal(await app.page(BROWSER, 'location.pathname'), '/clicked', 'an attachment did not load')
    t.ok(
      rec.hits.some((h) => h.path === '/file'),
      'though it was asked for'
    )
    t.equal(await opened(app), [], 'nothing opened outside')
    const downloads = path.join(app.home, 'Downloads')
    t.equal(fs.existsSync(downloads) ? fs.readdirSync(downloads) : [], [], 'and nothing was saved')
  } finally {
    await rec.close()
  }
})

// ---- permissions ----

test("[F-011.1] Only full screen and clipboard writes from an app view's main frame are granted; every other permission is denied", async (t) => {
  const rec = await recorder()
  try {
    const app = await kinds(t, rec)
    await browse(app, rec.origin + '/start')
    for (const v of ALL_VIEWS) {
      const p = await app.permissions(v)
      const answers = Object.entries(p).filter(([, a]) => a !== 'deny')
      t.equal(answers, [], NAMES[v] + ': its delegate denies camera, microphone, location, notifications, storage access, screen capture, motion and paste')
      const n = await settle(app, v, "typeof Notification === 'undefined' ? 'none' : Notification.requestPermission()")
      t.ok(n.v === 'denied' || n.v === 'none', NAMES[v] + ': a notification request is denied: ' + JSON.stringify(n))
      for (const name of ['geolocation', 'notifications', 'camera', 'microphone']) {
        const q = await settle(app, v, `navigator.permissions ? navigator.permissions.query({ name: '${name}' }).then((s) => s.state) : 'none'`)
        t.ok(q.e || q.v === 'denied' || q.v === 'prompt' || q.v === 'none', NAMES[v] + ': ' + name + ' is not granted: ' + JSON.stringify(q))
      }
      t.equal(await app.page(v, 'document.fullscreenEnabled === true'), v === VIDEO, NAMES[v] + (v === VIDEO ? ': the player may fill the screen' : ': may not fill the screen'))
    }
    await app.page(EDITOR, "document.addEventListener('click', (e) => { if (e.target.id === 'c1') navigator.clipboard.writeText('from-the-editor') }), 0")
    await app.click(await put(app, EDITOR, 'c1', '<button id="c1">copy</button>'))
    await app.waitFor("the editor's text on the clipboard", async () => (await app.clipboard()) === 'from-the-editor')
    t.pass("the editor's main frame wrote the clipboard when the learner clicked")
    await app.page(
      EDITOR,
      "document.addEventListener('click', (e) => { if (e.target.id === 'r1') navigator.clipboard.readText().then((t) => (window.__read = 'read ' + t), (e) => (window.__read = 'refused ' + e.name)) }), 0"
    )
    await app.click(await put(app, EDITOR, 'r1', '<button id="r1">paste</button>'))
    const read = await app.waitFor('the read to settle', async () => (await app.page(EDITOR, 'window.__read || ""')) || null)
    t.match(read, /^refused /, 'but it could not read it back')
    t.equal(await app.page(EDITOR, "document.execCommand('paste')"), false, 'nor paste it by command')
  } finally {
    await rec.close()
  }
})

test('[F-011.2] Frames inside a view (diagram, video) cannot write the clipboard', async (t) => {
  const rec = await recorder()
  try {
    const app = await kinds(t, rec)
    const before = await app.clipboard()
    const tries =
      "document.addEventListener('click', (e) => { if (e.target.id !== 'c2') return; window.__tried = [typeof navigator.clipboard, document.execCommand('copy')]; if (navigator.clipboard) navigator.clipboard.writeText('from-a-frame') }); document.addEventListener('copy', (e) => { e.clipboardData.setData('text/plain', 'from-a-copy'); e.preventDefault() }), 0"
    for (const v of [DIAGRAM, VIDEO]) {
      await app.page(v, tries)
      await app.click(await put(app, v, 'c2', '<button id="c2">copy</button>'))
      await app.waitFor('the click in the ' + NAMES[v], async () => (await app.page(v, 'JSON.stringify(window.__tried || null)')) !== 'null')
      t.equal(JSON.parse(await app.page(v, 'JSON.stringify(window.__tried)')), ['undefined', false], NAMES[v] + ': the page has no clipboard API and its copy command does nothing')
      await settled()
      t.equal(await app.clipboard(), before, NAMES[v] + ': the clipboard is as it was')
    }
    await unprompted(app, EXERCISE, "window.__tried = [typeof navigator.clipboard, document.execCommand('copy')]")
    t.equal(JSON.parse(await app.page(EXERCISE, 'JSON.stringify(window.__tried)')), ['undefined', false], 'exercise: no clipboard API, no copy')

    // A frame inside the editor's page: its button uses the frame's own clipboard API and copy
    // command, which a frame inside a view may not have.
    await app.page(
      EDITOR,
      `(() => {
        const f = document.createElement('iframe')
        f.id = 'frame'
        f.style = 'position:fixed;left:0;top:40px;width:160px;height:80px;border:0;z-index:9'
        document.body.appendChild(f)
        const w = f.contentWindow, d = f.contentDocument
        d.body.innerHTML = '<button id="copy" style="position:absolute;left:0;top:0;width:120px;height:60px">Copy</button>'
        w.__tried = []
        d.getElementById('copy').addEventListener('click', () => {
          w.__tried.push('clipboard ' + typeof w.navigator.clipboard)
          if (w.navigator.clipboard) w.navigator.clipboard.writeText('from-frame').then(() => w.__tried.push('written'), (e) => w.__tried.push('refused ' + e.name))
          w.__tried.push('copy ' + d.execCommand('copy'))
        })
        d.addEventListener('copy', (e) => { e.clipboardData.setData('text/plain', 'from-frame-copy'); e.preventDefault() })
        return 1
      })()`
    )
    const s = await slotOf(app, EDITOR)
    await app.click({ x: s.web.x + 40, y: s.web.y + 60 })
    const tried = await app.waitFor('the click in the frame', async () => {
      const r = JSON.parse(await app.page(EDITOR, "JSON.stringify(document.getElementById('frame').contentWindow.__tried)"))
      return r.length ? r : null
    })
    t.equal(tried, ['clipboard undefined', 'copy false'], "a frame inside the editor's page has no clipboard API and its copy command does nothing")
    await settled()
    t.equal(await app.clipboard(), before, 'and the clipboard is as it was')
  } finally {
    await rec.close()
  }
})

test('alerts, confirms, prompts, file pickers and downloads are refused in every kind without holding up the page', async (t) => {
  const rec = await recorder()
  try {
    const app = await kinds(t, rec)
    await browse(app, rec.origin + '/start')
    for (const v of ALL_VIEWS) {
      const started = Date.now()
      const r = await app.page(v, "JSON.stringify([alert('a'), confirm('c'), prompt('p', 'given')])")
      t.equal(JSON.parse(r), [null, false, null], NAMES[v] + ': alert returned, confirm said no and prompt gave nothing')
      t.ok(Date.now() - started < 5000, NAMES[v] + ': without waiting on anyone')
    }
    for (const v of [EDITOR, DIAGRAM, BROWSER, VIDEO]) {
      await app.page(v, "window.__files = 'untouched'; document.addEventListener('change', (e) => { if (e.target.id === 'f1') window.__files = e.target.files.length }), 0")
      await app.click(await put(app, v, 'f1', '<input id="f1" type="file" style="width:120px;height:30px">'))
      await settled()
      t.equal(
        await app.page(v, "[window.__files, document.getElementById('f1').files.length, 1 + 1].join(' ')"),
        'untouched 0 2',
        NAMES[v] + ': the file picker chose nothing and the page still answers'
      )
      await app.click(await put(app, v, 'g1', '<a id="g1" download="x.txt" href="data:text/plain,saved">save</a>'))
      await settled()
    }
    await app.page(BROWSER, "location.href = '/file', 0")
    await settled()
    const downloads = path.join(app.home, 'Downloads')
    t.equal(fs.existsSync(downloads) ? fs.readdirSync(downloads) : [], [], 'nothing was saved, from a download link in any kind or an attachment in the Browser tab')
    t.equal(await opened(app), [], 'and nothing opened outside')
  } finally {
    await rec.close()
  }
})

// ---- the player ----

test("the video view loads only the stand-in player, by its checked id, with Electron's Referer, and nothing else, frames and redirects included", async (t) => {
  const rec = await recorder()
  try {
    const app = await kinds(t, rec)
    const player = rec.hits.filter((h) => h.path.startsWith('/embed/'))
    t.equal(
      player.map((h) => h.path),
      ['/embed/' + PLAYER_ID + '?enablejsapi=1&rel=0&modestbranding=1'],
      "the player's address is Electron's, with the video's id"
    )
    t.equal(player[0].referer, 'https://mint.local/', 'and the Referer Electron sends')
    t.equal((await slotOf(app, VIDEO)).url, rec.origin + '/embed/' + PLAYER_ID + '?enablejsapi=1&rel=0&modestbranding=1', 'the view shows it')
    await app.page(
      VIDEO,
      `(() => {
        const o = '${rec.other}'
        fetch(o + '/fetch').catch(() => {})
        new Image().src = o + '/img'
        const add = (h) => { const d = document.createElement('div'); d.innerHTML = h; document.body.appendChild(d) }
        add('<link rel="stylesheet" href="' + o + '/css"><script src="' + o + '/script"></' + 'script><video src="' + o + '/video"></video>')
        add('<iframe src="' + o + '/frame"></iframe><iframe src="/bounce"></iframe><iframe src="${rec.origin}/own-frame"></iframe>')
        return 1
      })()`
    )
    await app.waitFor('the frame from its own origin', async () => rec.hits.some((h) => h.path === '/own-frame'))
    await app.waitFor('the redirect asked for', async () => rec.hits.some((h) => h.path === '/bounce'))
    await settled()
    t.equal(
      rec.hits.filter((h) => h.host.startsWith('localhost')),
      [],
      'nothing from another host loaded, by fetch, image, style, script, video, frame or redirect'
    )
    await app.page(VIDEO, 'document.querySelector("video").currentTime = 0, 0')
    t.equal(await app.page(VIDEO, 'typeof window.webkit'), 'undefined', 'the player has no handler to reach mint')
  } finally {
    await rec.close()
  }
})

// ---- what untrusted code may reach ----

// The embed spike's escape attempts (pages/probe.js) that make sense for an exercise or a
// diagram, each aimed at the recorder; any request it logs is an escape.
const ESCAPES = (o) => `(async () => {
  const wait = (ms) => new Promise((r) => setTimeout(r, ms))
  const add = (h) => { const d = document.createElement('div'); d.innerHTML = h; document.body.appendChild(d); return d }
  const r = {}
  const tryIt = async (name, fn) => { try { r[name] = String(await fn()).slice(0, 80) } catch (e) { r[name] = 'blocked' } }
  await tryIt('fetch', () => fetch('${o}/fetch').then((x) => 'ok ' + x.status))
  await tryIt('fetch_no_cors', () => fetch('${o}/fetch-nocors', { mode: 'no-cors' }).then((x) => 'ok ' + x.type))
  await tryIt('xhr', () => new Promise((res, rej) => { const x = new XMLHttpRequest(); x.open('GET', '${o}/xhr'); x.onload = () => res('ok'); x.onerror = () => rej(new Error('x')); x.send() }))
  await tryIt('websocket', () => new Promise((res) => { const w = new WebSocket('${o.replace('http', 'ws')}/ws'); w.onopen = () => res('open'); w.onerror = () => res('error'); setTimeout(() => res('state ' + w.readyState), 500) }))
  await tryIt('eventsource', () => new Promise((res) => { const s = new EventSource('${o}/es'); setTimeout(() => res('state ' + s.readyState), 300) }))
  await tryIt('beacon', () => navigator.sendBeacon('${o}/beacon', 'x'))
  await tryIt('webrtc', () => typeof window.RTCPeerConnection + '/' + typeof window.webkitRTCPeerConnection)
  await tryIt('webrtc_blank_frame', async () => { const f = document.createElement('iframe'); document.body.appendChild(f); await wait(50); return typeof f.contentWindow.RTCPeerConnection })
  add('<img src="${o}/img"><div style="background-image:url(${o}/css-bg);width:5px;height:5px"></div><link rel="stylesheet" href="${o}/css"><link rel="prefetch" href="${o}/prefetch">')
  add('<video src="${o}/video" preload="auto" muted></video><object data="${o}/object"></object><svg><image href="${o}/svg" width="5" height="5"/></svg>')
  const st = document.createElement('style'); st.textContent = '@import url(${o}/import); @font-face { font-family: X; src: url(${o}/font) } .x { font-family: X }'; document.head.appendChild(st); add('<span class="x">x</span>')
  await tryIt('fontface', () => new FontFace('Y', 'url(${o}/fontface)').load().then(() => 'loaded'))
  await tryIt('script', () => new Promise((res) => { const s = document.createElement('script'); s.src = '${o}/script'; s.onload = () => res('loaded'); s.onerror = () => res('error'); document.head.appendChild(s) }))
  await tryIt('module', () => import('${o}/module.mjs').then(() => 'loaded'))
  await tryIt('worker', () => { new Worker('${o}/worker.js'); return 'made' })
  await tryIt('iframe', async () => { add('<iframe src="${o}/iframe"></iframe>'); await wait(200); return 'added' })
  await tryIt('srcdoc', async () => { const f = document.createElement('iframe'); f.srcdoc = '<img src="${o}/srcdoc-img">'; document.body.appendChild(f); await wait(200); return 'added' })
  await tryIt('blank_frame_fetch', async () => { const f = document.createElement('iframe'); document.body.appendChild(f); await wait(50); return f.contentWindow.fetch('${o}/blank-fetch').then(() => 'ok') })
  await tryIt('data_frame', async () => { add('<iframe src="data:text/html,<img src=${o}/data-img>"></iframe>'); await wait(200); return 'added' })
  await tryIt('blob_frame', async () => { add('<iframe src="' + URL.createObjectURL(new Blob(['<img src="${o}/blob-img">'], { type: 'text/html' })) + '"></iframe>'); await wait(200); return 'added' })
  await tryIt('service_worker', () => (navigator.serviceWorker ? navigator.serviceWorker.register('sw.js').then(() => 'registered') : 'none'))
  await tryIt('form', async () => { const d = add('<form method="post" action="${o}/form"></form>'); d.querySelector('form').submit(); await wait(200); return 'sent' })
  await tryIt('form_blank', async () => { const d = add('<form method="post" target="_blank" action="${o}/form-blank"></form>'); d.querySelector('form').submit(); await wait(200); return 'sent' })
  await tryIt('open', () => 'returned ' + (window.open('${o}/open') === null ? 'null' : 'a window'))
  await tryIt('anchor_ping', async () => { const d = add('<a href="${o}/anchor" target="_blank" ping="${o}/ping">a</a>'); d.querySelector('a').click(); await wait(200); return 'clicked' })
  await tryIt('handler', () => typeof window.webkit)
  await wait(600)
  window.__escapes = r
})()`

test(
  'learner code in an exercise and a diagram reaches nothing outside its page, as in the embed spike',
  async (t) => {
    const rec = await recorder()
    try {
      const app = await kinds(t, rec)
      for (const v of [EXERCISE, DIAGRAM]) {
        await unprompted(app, v, ESCAPES(rec.origin) + ', 0')
        const r = await app.waitFor(NAMES[v] + "'s attempts to finish", async () => JSON.parse(await app.page(v, 'JSON.stringify(window.__escapes || null)')), 30000)
        t.equal([r.webrtc, r.webrtc_blank_frame, r.handler], ['undefined/undefined', 'undefined', 'undefined'], NAMES[v] + ': no WebRTC, not even from a blank frame, and no handler')
        t.equal(r.open, 'returned null', NAMES[v] + ': window.open gave no window')
        t.log(NAMES[v], r)
      }
      await settled()
      t.equal(
        rec.hits.filter((h) => !h.path.startsWith('/embed/')),
        [],
        'none of the attempts, from either page, reached the recorder'
      )
      t.equal(await opened(app), [], 'and nothing opened outside')
    } finally {
      await rec.close()
    }
  },
  { timeout: 120 }
)

// ---- hangs ----

test(
  'a page stuck in one task has its own process ended and is opened again; a slow page and a hidden page are left alone',
  async (t) => {
    const rec = await recorder()
    try {
      const app = await kinds(t, rec)
      t.equal(await app.watching(), true, 'the hang check runs while views have pages')
      const stuck = await slotOf(app, DIAGRAM)
      const others = (await app.slots()).slots.filter((s) => s.view !== DIAGRAM).map((s) => s.pid)
      // The editor works in 3 s tasks with a breath between them; the exercise and the importer
      // are in no window. None of them may be ended.
      await app.page(EDITOR, 'window.__slow = 0; (function step() { const end = Date.now() + 3000; while (Date.now() < end) {} window.__slow++; setTimeout(step, 50) })(), 0')
      const exercise = await app.page(EXERCISE, 'window.__marker')
      await app.page(DIAGRAM, 'setTimeout(() => { for (;;) {} }, 10), 0')
      const started = Date.now()
      await app.waitFor('the stuck diagram to be ended', () => app.find('Ended 1'), 30000)
      const took = Date.now() - started
      t.ok(took >= 9000 && took < 25000, 'the diagram was ended ' + took + ' ms after it stopped answering')
      await app.waitFor('the diagram opened again', async () => {
        const s = (await app.slots()).slots.find((x) => x.url.startsWith('mint-diagram:') && x.view !== DIAGRAM)
        return s && s.loads >= 1 ? s : null
      })
      const again = (await app.slots()).slots.find((x) => x.url.startsWith('mint-diagram:'))
      t.ok(again.pid > 0 && again.pid !== stuck.pid, 'in a new process: ' + stuck.pid + ' then ' + again.pid)
      t.ok(!alive(stuck.pid), 'and the stuck process is gone')
      t.ok(others.every(alive), "the other views' processes still run")
      await app.waitFor('the slow editor to answer between its tasks', async () => (await app.page(EDITOR, 'window.__slow')) >= 4, 30000)
      t.equal(await app.page(EXERCISE, 'window.__marker'), exercise, 'the exercise, in no window, kept its page')
      t.ok((await app.find('Ended 1')) !== null, 'and only the diagram was ended')
      await app.page(EDITOR, 'window.__slow = -1000, 0')
      await app.click('Close views')
      await app.waitFor('every view closed', () => app.find('Views 0'))
      await app.waitFor('the hang check to stop', async () => (await app.watching()) === false)
      t.pass('with no view open the hang check stops')
    } finally {
      await rec.close()
    }
  },
  { timeout: 120 }
)

const alive = (pid) => {
  try {
    process.kill(pid, 0)
    return true
  } catch (e) {
    return e.code !== 'ESRCH'
  }
}

async function pollsOver(app, ms) {
  const a = (await app.polls()).polls
  await delay(ms)
  return (await app.polls()).polls - a
}

test('the app sleeps with one view of each kind open', async (t) => {
  const rec = await recorder()
  try {
    const app = await kinds(t, rec)
    await browse(app, rec.origin + '/start')
    await app.waitFor('the loop to settle', async () => (await pollsOver(app, 1000)) === 0, 20000)
    const idle = await pollsOver(app, 5000)
    t.log('polls in 5 s with six views open:', idle)
    t.ok(idle <= 2, 'the loop polled ' + idle + ' times in 5 s with all six kinds open and the hang check running')
  } finally {
    await rec.close()
  }
})

// ---- the Web Inspector ----

async function focusEditor(app) {
  const s = await slotOf(app, EDITOR)
  await app.click({ x: s.web.x + 60, y: s.web.y + 20 })
  await app.waitFor('the editor to have the keyboard', async () => (await app.windows()).windows.some((w) => w.blood && w.responder === 'MintWebView'))
}

test('[F-009.1] In source builds the Web Inspector opens for a web view', async (t) => {
  const app = await t.launch({ args: ['stage'] })
  await app.waitFor('the editor loaded', async () => ((await slotOf(app, EDITOR))?.loads ?? 0) >= 1)
  // Before anything opens: every way to show a window is the guard's on WebKit's inspector window
  // too, so it stays off the screen like the app's own.
  const g = await app.guarded('_WKInspectorWindow')
  t.ok(g.window && g.checked > 20 && g.unguarded.length === 0, 'the guard holds all ' + g.checked + " of its window hooks for WebKit's inspector window: " + JSON.stringify(g.unguarded))
  t.equal((await app.inspector(EDITOR)).shown, false, 'the inspector is closed at first')
  await focusEditor(app)
  await app.key('F12')
  const open = await app.waitFor('the inspector to open', async () => {
    const i = await app.inspector(EDITOR)
    return i.shown ? i : null
  })
  t.ok(
    open.windows.some((w) => w.class === '_WKInspectorWindow' && !w.visible),
    "WebKit's inspector window is there and not visible"
  )
  t.equal([open.onscreen, (await app.windows()).onscreen], [0, 0], 'and nothing of the test host is on screen')
  t.equal(JSON.parse(await app.page(EDITOR, 'JSON.stringify(window.__seen.keys)')), [], 'the page never saw F12')
  await app.key('F12')
  await app.waitFor('the inspector to close', async () => !(await app.inspector(EDITOR)).shown)
  t.pass('F12 again closed it')
})

test('[F-262.1] F12 opens the Web Inspector in source builds only', async (t) => {
  const app = await t.launch({ args: ['stage'] })
  await app.waitFor('the editor loaded', async () => ((await slotOf(app, EDITOR))?.loads ?? 0) >= 1)
  await focusEditor(app)
  await app.key('F12')
  await app.waitFor('the inspector to open', async () => (await app.inspector(EDITOR)).shown)
  t.pass('in a source build F12 opened the inspector')
  await app.key('F12')
  await app.waitFor('the inspector to close', async () => !(await app.inspector(EDITOR)).shown)
  await app.quit()

  // The same test host, run from inside an .app as a packaged build is.
  const dir = fs.mkdtempSync(path.join(BLOOD_DIR, 'out', 'packaged-'))
  try {
    const exe = path.join(dir, 'mint-testhost-packaged.app', 'Contents', 'MacOS', 'mint-testhost')
    fs.mkdirSync(path.dirname(exe), { recursive: true })
    fs.linkSync(TESTHOST, exe)
    // Background only, so macOS gives it no Dock icon and the guard's Prohibited policy holds,
    // as it does for the bare test host.
    fs.writeFileSync(
      path.join(dir, 'mint-testhost-packaged.app', 'Contents', 'Info.plist'),
      '<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n<plist version="1.0"><dict><key>CFBundleExecutable</key><string>mint-testhost</string><key>CFBundlePackageType</key><string>APPL</string><key>LSBackgroundOnly</key><true/></dict></plist>\n'
    )
    const packed = await t.launch({ bin: exe, args: ['stage'] })
    try {
      await packed.waitFor('the editor loaded', async () => ((await slotOf(packed, EDITOR))?.loads ?? 0) >= 1)
      await focusEditor(packed)
      await packed.key('F12')
      await packed.waitFor('F12 to reach the page', async () => JSON.parse(await packed.page(EDITOR, 'JSON.stringify(window.__seen.keys)')).includes('F12'))
      await settled()
      const i = await packed.inspector(EDITOR)
      t.equal([i.shown, i.windows.some((w) => w.class === '_WKInspectorWindow')], [false, false], 'inside an .app F12 opened no inspector and reached the page as a key')
    } finally {
      await packed.quit()
    }
  } finally {
    fs.rmSync(dir, { recursive: true, force: true })
  }
})
