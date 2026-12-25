// The driver every scenario goes through: each command, its refusals, and what it shows of the
// app. Nothing here proves a registry part; F-032.3 is app/e2e/hidden.e2e.mjs.
import { test, EXIT } from '../../../scripts/lib/e2e.mjs'
import { probeEnv } from './probe.mjs'

const delay = (ms) => new Promise((r) => setTimeout(r, ms))

test('bad commands and arguments get an error and the test host keeps running', async (t) => {
  const app = await t.launch()
  await app.waitFor('the window', () => app.find('Next'))
  t.equal((await app.send('ping')).pid, app.pid, "ping answers with the test host's pid")
  const refusals = [
    ['not json', /each line must be one JSON object/],
    ['[1, 2]', /each line must be one JSON object/],
    ['{"id": {"a": 1}, "cmd": "ping"}', /id must be a number or a string/],
    ['{"id": 1}', /cmd must be a string/],
    ['{"id": 1, "cmd": "explode"}', /unknown command explode; known: ping, windows/],
    ['{"id": 1, "cmd": "click"}', /needs numbers x and y/],
    ['{"id": 1, "cmd": "click", "x": "10", "y": 10}', /needs numbers x and y/],
    ['{"id": 1, "cmd": "click", "x": 10, "y": 10, "button": "middle"}', /button must be left or right/],
    ['{"id": 1, "cmd": "click", "x": 10, "y": 10, "count": 7}', /count must be 1, 2 or 3/],
    ['{"id": 1, "cmd": "click", "x": 10, "y": 10, "window": 999999}', /no window numbered 999999/],
    ['{"id": 1, "cmd": "click", "x": 10, "y": 10, "window": true}', /window must be a window number/],
    ['{"id": 1, "cmd": "right_click", "x": 1e999, "y": 10}', /each line must be one JSON object|needs numbers x and y/],
    ['{"id": 1, "cmd": "key"}', /key must name a key/],
    ['{"id": 1, "cmd": "key", "key": "Hyper"}', /unknown key Hyper/],
    ['{"id": 1, "cmd": "key", "key": "a", "mods": ["hyper"]}', /unknown modifier hyper/],
    ['{"id": 1, "cmd": "key", "key": "a", "mods": "cmd"}', /mods must be a list/],
    ['{"id": 1, "cmd": "type", "text": 5}', /text must be a string/],
    ['{"id": 1, "cmd": "scroll", "x": 10, "y": 10, "dy": "down"}', /dx and dy must be numbers/],
    ['{"id": 1, "cmd": "drag", "from": {"x": 1, "y": 1}}', /to must be/],
    ['{"id": 1, "cmd": "drag", "from": {"x": 1, "y": 1}, "to": {"x": 2, "y": 2}, "steps": 0}', /steps must be a whole number/],
    ['{"id": 1, "cmd": "views", "window": "main"}', /window must be a window number/],
    ['{"id": 1, "cmd": "tree", "window": 999999}', /no window numbered 999999/],
    ['{"id": 1, "cmd": "js"}', /code must be a string/],
    ['{"id": 1, "cmd": "js", "code": "1", "view": -1}', /view must be the index of a web view/],
    ['{"id": 1, "cmd": "js", "code": "1 + 1"}', /no web view 0: the app has 0/]
  ]
  for (const [line, want] of refusals) {
    const r = await app.raw(line)
    t.match(r.error ?? '', want, 'the driver refuses ' + line)
  }
  t.match((await app.raw('x'.repeat((1 << 20) + 10))).error ?? '', /longer than 1 MiB/, 'an overlong line is refused')
  t.equal((await app.send('ping')).pid, app.pid, 'the driver still answers after every refusal')
  t.ok(await app.find('Next'), 'the app still shows its window')
  t.equal(app.exitCode, undefined, 'the test host never exited')
})

test('clicks and keys reach the app in its hidden window', async (t) => {
  const app = await t.launch()
  const next = await app.waitFor('the first tour step', () => app.find('Next'))
  const click = await app.click(next)
  t.equal(click.taken, 3, 'the app took the move, the press and the release')
  await app.waitFor('the second step after a click', () => app.find('Learn by doing'))
  t.equal((await app.key('Right')).taken, 2, 'the app took the key down and up')
  await app.waitFor('the third step after Right', () => app.find('Keep what sticks'))
  await app.key('Left')
  await app.waitFor('the second step after Left', () => app.find('Learn by doing'))
  await app.click('Back')
  await app.waitFor('the first step after Back', () => app.find('Pick what to learn'))
  t.equal((await app.click(next, { count: 2 })).taken, 5, 'a double click is a move and two press-release pairs')
  await app.waitFor('two steps on from a double click', () => app.find('Keep what sticks'))
})

test("type, scroll, drag and right click are taken by the app's own window", async (t) => {
  const app = await t.launch()
  await app.waitFor('the window', () => app.find('Next'))
  const typed = await app.type('Hi there')
  t.equal(typed.taken, 16, 'each of the 8 characters went to the window as a key down and up')
  t.equal((await app.type('a\nb')).taken, 6, 'a line break is the Return key')
  t.equal((await app.key('a', ['cmd', 'shift'])).taken, 2, 'a chord is one key down and up')
  t.equal((await app.scroll({ x: 480, y: 320 }, 0, -40)).taken, 2, 'a scroll is a move and one wheel event, both for the window')
  t.equal((await app.drag({ x: 300, y: 300 }, { x: 400, y: 320 }, 5)).taken, 8, 'a drag is a move, a press, 5 drags and a release')
  t.equal((await app.rightClick({ x: 480, y: 320 })).taken, 3, 'a right click is a move, a press and a release')
  t.ok(await app.find('Pick what to learn'), 'none of it changed the tour step, which only Next, Back and arrows do')
})

test('polls tell a sleeping app from a busy one, and the driver never wakes it', async (t) => {
  const app = await t.launch()
  await app.waitFor('the window', () => app.find('Next'))
  await delay(500)
  const a = await app.polls()
  for (let i = 0; i < 20; i++) await app.windows()
  await delay(1500)
  const b = await app.polls()
  t.ok(b.waiting, 'an idle app is asleep in its poll')
  t.ok(b.polls - a.polls <= 6, 'asleep for 1.5 s while the driver answered 20 commands, it polled ' + (b.polls - a.polls) + ' times')
  await app.drag({ x: 100, y: 100 }, { x: 500, y: 500 }, 100)
  const c = await app.polls()
  t.ok(c.polls - b.polls >= 100, 'taking 103 input events it polled ' + (c.polls - b.polls) + ' times')
})

test('the guard keeps what it blocked with its arguments, and the app writes only a private pasteboard', async (t) => {
  const app = await t.launch({ env: (home) => probeEnv(home, 'outside') })
  await app.waitFor('the window', () => app.find('Next'))
  const blocked = await app.waitFor('openURL: in the blocked list', async () => {
    const b = await app.blocked()
    return b.calls.some((c) => c.call.endsWith(' openURL:]')) && b
  })
  const open = blocked.calls.find((c) => c.call.endsWith(' openURL:]'))
  t.equal(open.arg, 'https://example.com/mint-guard-test?from=app', 'the blocked call keeps the address the app gave')
  t.ok(
    blocked.calls.some((c) => c.call === '-[NSApplication setActivationPolicy:]' && c.arg === '0'),
    'it keeps the policy the shell asked for (0, Regular)'
  )
  t.equal(blocked.total, blocked.calls.length, 'nothing was dropped from the list')
  t.equal(await app.waitFor('the pasteboard write', async () => (await app.clipboard()) || false), 'written by the app', 'clipboard reads what the app wrote')
  t.match(app.stderr, /probe: openURL: answered 0/, 'openURL: told the app it opened nothing')
  t.match(app.stderr, /probe: wrote the pasteboard named /, 'the app wrote a pasteboard')
  t.ok(!/named Apple CFPasteboard general/.test(app.stderr), 'the pasteboard the app wrote is not the general one')
})

test('windows, views and memory describe the test host and its window', async (t) => {
  const app = await t.launch()
  await app.waitFor('the window', () => app.find('Next'))
  const w = await app.windows()
  const main = w.windows.find((x) => x.blood)
  t.equal(main.title, 'Mint', "the window has the app's title")
  t.equal(main.alpha, 0, 'the guard keeps the window transparent')
  const views = await app.views()
  t.equal(views.window, main.number, "views describes the app's window")
  const names = []
  const walk = (v, depth) => (names.push(depth + ' ' + v.class), v.children.forEach((c) => walk(c, depth + 1)))
  walk(views.root, 0)
  t.ok(
    names.some((n) => n.endsWith(' UiMetalView')),
    "Blood's view is in the window: " + names.join(', ')
  )
  const mem = await app.memory()
  const self = mem.processes.find((p) => p.pid === app.pid)
  t.ok(self && self.name === 'mint-testhost', 'memory names the test host itself')
  t.ok(mem.footprint >= self.footprint && self.footprint > 10e6, 'memory counts the whole tree (' + Math.round(mem.footprint / 1e6) + ' MB)')
  const nodes = await app.nodes()
  const next = nodes.find((n) => n.name === 'Next')
  t.equal(next.role, 'AXButton', 'the tree gives roles as a screen reader reads them')
  t.ok(next.frame.x > 0 && next.frame.x + next.frame.w <= 960 && next.frame.y + next.frame.h <= 640, "frames are in the window's points")
})

test('quit ends the app with its own exit code, and so does losing the runner', async (t) => {
  const app = await t.launch()
  await app.waitFor('the window', () => app.find('Next'))
  t.equal(await app.quit(), 0, 'quit is answered and the app exits 0')
  const orphan = await t.launch()
  await orphan.waitFor('the window', () => orphan.find('Next'))
  orphan.input.end()
  const code = await orphan.exited
  t.equal(code, EXIT.RUNNER_GONE, 'a test host whose runner is gone ends itself')
})
