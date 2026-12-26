// Starts the test host in app mode and drives it over its two driver descriptors. Each app gets
// a fresh home of its own, runs in a process group of its own, and is ended by its pid, never by
// name. Every app still running is ended, and its home removed, by closeAll(), which the runner
// calls after each test, on a time limit and on Ctrl-C.
import { spawn, spawnSync } from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

export const BLOOD_DIR = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..')
export const TESTHOST = path.join(BLOOD_DIR, 'out/mint-testhost')

// The test host's own exit codes (packages/testhost/testhost.blood).
export const EXIT = { REFUSED: 20, NO_DRIVER: 21, NO_GPU: 10, WATCHDOG: 3, RUNNER_GONE: 70 }

export class NoGpu extends Error {}

const live = new Set()

export function freshHome() {
  const home = fs.mkdtempSync(path.join(fs.realpathSync(os.tmpdir()), 'mint-e2e-'))
  fs.chmodSync(home, 0o700)
  fs.mkdirSync(path.join(home, 'tmp'), { mode: 0o700 })
  return home
}

// The environment a test host gets: the fresh home and nothing of the caller's but PATH.
export function homeEnv(home, extra = {}) {
  return { PATH: process.env.PATH ?? '/usr/bin:/bin', HOME: home, CFFIXED_USER_HOME: home, TMPDIR: path.join(home, 'tmp'), LANG: 'en_US.UTF-8', ...extra }
}

const delay = (ms) => new Promise((r) => setTimeout(r, ms))

// The promise's value, or `late` after ms; the timer never outlives the race.
async function within(promise, ms, late) {
  let timer
  try {
    return await Promise.race([promise, new Promise((r) => (timer = setTimeout(() => r(late), ms)))])
  } finally {
    clearTimeout(timer)
  }
}

export class App {
  // prepare(home), when given, runs on the fresh home before the test host starts, to lay files
  // the app should find there.
  constructor({ bin = TESTHOST, args = ['app'], env = {}, home, readyMs = 30000, driver = true, prepare } = {}) {
    this.home = home ?? freshHome()
    this.ownHome = !home
    prepare?.(this.home)
    this.stderr = ''
    this.stdout = ''
    this.next = 1
    this.pending = new Map()
    this.events = []
    this.exitCode = undefined
    this.signal = undefined
    const stdio = driver ? ['ignore', 'pipe', 'pipe', 'pipe', 'pipe'] : ['ignore', 'pipe', 'pipe']
    // env may be a function of the home, for settings that live inside it.
    const extra = typeof env === 'function' ? env(this.home) : env
    this.proc = spawn(bin, args, { cwd: this.home, env: homeEnv(this.home, extra), stdio, detached: true })
    live.add(this)
    this.pid = this.proc.pid
    this.proc.stdout.on('data', (b) => (this.stdout += b))
    this.proc.stderr.on('data', (b) => (this.stderr += b))
    this.exited = new Promise((resolve) =>
      this.proc.on('exit', (code, signal) => {
        this.exitCode = code
        this.signal = signal
        for (const p of this.pending.values()) p.reject(new Error('the test host exited (' + (code ?? signal) + ') before answering ' + p.cmd + this.tail()))
        this.pending.clear()
        resolve(code ?? 128)
      })
    )
    this.proc.on('error', (e) => (this.spawnError = e))
    this.input = this.proc.stdio[3]
    this.input?.on('error', () => {})
    let buf = ''
    this.proc.stdio[4]?.on('data', (b) => {
      buf += b
      for (let i; (i = buf.indexOf('\n')) >= 0;) {
        const line = buf.slice(0, i)
        buf = buf.slice(i + 1)
        if (line) this.receive(line)
      }
    })
    this.ready = this.waitReady(readyMs)
  }

  tail() {
    const err = this.stderr.trim().split('\n').slice(-8).join('\n')
    return err ? '\ntest host stderr:\n' + err : ''
  }

  receive(line) {
    let m
    try {
      m = JSON.parse(line)
    } catch {
      this.events.push({ event: 'garbled', line })
      return
    }
    if (m.event) {
      this.events.push(m)
      if (m.event === 'ready') this.onReady?.()
      return
    }
    if (this.rawWaiter) {
      const w = this.rawWaiter
      this.rawWaiter = null
      w(m)
      return
    }
    const p = this.pending.get(m.id)
    if (!p) return
    this.pending.delete(m.id)
    if (m.ok) p.resolve(m.result)
    else p.reject(Object.assign(new Error(p.cmd + ': ' + m.error), { refused: true, driverError: m.error }))
  }

  async waitReady(ms) {
    const ready = new Promise((r) => (this.onReady = r))
    if (this.events.some((e) => e.event === 'ready')) return
    const t = await within(Promise.race([ready.then(() => 'ready'), this.exited.then(() => 'exited')]), ms, 'late')
    if (t === 'ready') return
    if (t === 'exited') {
      if (this.exitCode === EXIT.NO_GPU) throw new NoGpu('no Metal device: the test host cannot draw a window' + this.tail())
      throw new Error('the test host exited with ' + (this.exitCode ?? this.signal) + ' before its driver was ready' + this.tail())
    }
    throw new Error('the test host was not ready within ' + ms / 1000 + ' s' + this.tail())
  }

  // One raw driver command; the answer's result, or a rejection with the driver's error.
  async send(cmd, args = {}, ms = 20000) {
    await this.ready
    if (this.exitCode !== undefined) throw new Error('the test host has exited (' + this.exitCode + '); cannot send ' + cmd + this.tail())
    const id = this.next++
    const answer = new Promise((resolve, reject) => this.pending.set(id, { resolve, reject, cmd }))
    this.input.write(JSON.stringify({ id, cmd, ...args }) + '\n')
    let timer
    const late = new Promise((_, reject) => (timer = setTimeout(() => reject(new Error(cmd + ': no answer within ' + ms / 1000 + ' s' + this.tail())), ms)))
    try {
      return await Promise.race([answer, late])
    } finally {
      clearTimeout(timer)
      this.pending.delete(id)
    }
  }

  // A line exactly as given, for tests of the driver's own refusals: the next answer, whatever
  // its id. Send nothing else until it is answered.
  async raw(line, ms = 20000) {
    await this.ready
    const answer = new Promise((resolve) => (this.rawWaiter = resolve))
    this.input.write(line + '\n')
    const m = await within(answer, ms, { ok: false, error: 'no answer within ' + ms / 1000 + ' s' })
    this.rawWaiter = null
    return m.ok ? { result: m.result } : { error: m.error }
  }

  windows() {
    return this.send('windows')
  }
  views(window) {
    return this.send('views', window === undefined ? {} : { window })
  }
  async tree(window) {
    return (await this.send('tree', window === undefined ? {} : { window })).windows
  }
  polls() {
    return this.send('polls')
  }
  blocked() {
    return this.send('blocked')
  }
  async clipboard() {
    return (await this.send('clipboard')).text
  }
  memory() {
    return this.send('memory')
  }
  js(code, view) {
    return this.send('js', view === undefined ? { code } : { code, view })
  }
  // The value of an expression in the page of the host's view `web` (an id from slots()).
  async page(web, code) {
    return (await this.send('js', { code, web })).value
  }
  // What the UI delegate of the host's view `web` answers to each permission WebKit can ask it for.
  permissions(web) {
    return this.send('permissions', { web })
  }
  // Whether the Web Inspector of the host's view `web` shows, with every window of the app.
  inspector(web) {
    return this.send('inspector', { web })
  }
  // Which of the guard's window hooks still hold for the class named `cls`.
  guarded(cls) {
    return this.send('guarded', { class: cls })
  }
  // Whether the host's hang timer runs.
  async watching() {
    return (await this.send('watching')).watching
  }
  // The host's web views in windows, each with its frame and counts, and each window's order of
  // content views, bottom first.
  slots() {
    return this.send('slots')
  }
  hit(at) {
    const args = this.pointOf(at)
    if (at?.window !== undefined) args.window = at.window
    return this.send('hit', args)
  }
  ime(marked, commit) {
    return this.send('ime', { marked, commit })
  }
  key(key, mods) {
    return this.send('key', mods ? { key, mods } : { key })
  }
  type(text) {
    return this.send('type', { text })
  }
  scroll(at, dx, dy) {
    return this.send('scroll', { ...this.pointOf(at), dx, dy })
  }
  drag(from, to, steps) {
    return this.send('drag', { from: this.pointOf(from), to: this.pointOf(to), ...(steps ? { steps } : {}) })
  }

  pointOf(at) {
    if (at && typeof at.x === 'number' && typeof at.y === 'number' && !at.frame) return { x: at.x, y: at.y }
    const f = at?.frame
    if (!f) throw new Error('give a point {x, y} or a node from find()')
    return { x: f.x + f.w / 2, y: f.y + f.h / 2 }
  }

  // Every node of every Blood window, flat, each with the name a person would read.
  async nodes() {
    const out = []
    const walk = (n, window) => {
      out.push({ ...n, window, name: nameOf(n) })
      for (const c of n.children ?? []) walk(c, window)
    }
    for (const w of await this.tree()) for (const n of w.nodes) walk(n, w.window)
    return out
  }

  // The one node whose name is \`name\` (and role, when given); fails naming what is there.
  async find(name, { role } = {}) {
    const all = await this.nodes()
    const hits = all.filter((n) => n.name === name && (!role || n.role === role))
    if (hits.length === 1) return hits[0]
    throw new Error((hits.length ? hits.length + ' nodes are' : 'no node is') + ' named ' + JSON.stringify(name) + (role ? ' with role ' + role : '') + '\n' + outline(await this.tree()))
  }

  async waitFor(what, check, ms = 10000) {
    const end = Date.now() + ms
    let last
    for (;;) {
      try {
        last = await check()
        if (last) return last
      } catch (e) {
        last = e
      }
      if (Date.now() > end) throw new Error('waited ' + ms / 1000 + ' s for ' + what + (last instanceof Error ? ': ' + last.message : ''))
      await delay(50)
    }
  }

  // Waits for a node with this name, then clicks its middle.
  async click(at, opts = {}) {
    const target = typeof at === 'string' ? await this.waitFor(JSON.stringify(at), () => this.find(at, opts)) : at
    const args = { ...this.pointOf(target), ...(opts.button ? { button: opts.button } : {}), ...(opts.count ? { count: opts.count } : {}) }
    if (target.window !== undefined) args.window = target.window
    return this.send('click', args)
  }

  async rightClick(at) {
    return this.click(at, { button: 'right' })
  }

  // Asks the app to quit as Cmd-Q would, and waits for its exit code.
  async quit(ms = 15000) {
    await this.send('quit')
    const code = await within(this.exited, ms, null)
    if (code === null) throw new Error('the test host did not exit within ' + ms / 1000 + ' s of quit' + this.tail())
    return code
  }

  // Ends the process group if it still runs, waits for it, and removes the home.
  async close() {
    if (this.exitCode === undefined && this.signal === undefined && !this.spawnError) {
      try {
        process.kill(-this.pid, 'SIGKILL')
      } catch {}
      await within(this.exited, 5000, null)
    }
    live.delete(this)
    if (this.ownHome) fs.rmSync(this.home, { recursive: true, force: true })
  }
}

export const nameOf = (n) => n.title || n.label || (typeof n.value === 'string' ? n.value : '')

export function outline(windows) {
  const lines = []
  const walk = (n, depth) => {
    const f = n.frame
    lines.push(
      '  '.repeat(depth + 1) + n.role + (nameOf(n) ? ' ' + JSON.stringify(nameOf(n)) : '') + (f ? ' @' + [f.x, f.y, f.w, f.h].map((v) => Math.round(v)).join(',') : '') + (n.focused ? ' focused' : '')
    )
    for (const c of n.children ?? []) walk(c, depth + 1)
  }
  if (!windows?.length) return '(no Blood window)'
  for (const w of windows) {
    lines.push('window ' + w.window + (w.nodes.length ? '' : ' (no accessibility nodes)'))
    for (const n of w.nodes) walk(n, 0)
  }
  return lines.join('\n')
}

export async function launch(opts) {
  const app = new App(opts)
  try {
    await app.ready
  } catch (e) {
    await app.close()
    throw e
  }
  return app
}

// WebKit writes one key to the test host's defaults domain through cfprefsd, which ignores the
// private home (embed spike), so the domain lands in the real ~/Library/Preferences. Nothing
// else of the test host's is ever there, and it is removed once no test host runs.
export const STRAY_PREFS = path.join(os.homedir(), 'Library/Preferences/mint-testhost.plist')

export function removeStrayPrefs() {
  if (live.size || !fs.existsSync(STRAY_PREFS)) return
  spawnSync('defaults', ['delete', 'mint-testhost'], { stdio: 'ignore' })
  fs.rmSync(STRAY_PREFS, { force: true })
}

// Ends every app this process started and removes their homes; synchronous enough for exit.
export async function closeAll() {
  await Promise.all([...live].map((a) => a.close()))
  removeStrayPrefs()
}

export function killAllNow() {
  for (const a of live) {
    try {
      process.kill(-a.pid, 'SIGKILL')
    } catch {}
    if (a.ownHome) fs.rmSync(a.home, { recursive: true, force: true })
  }
  live.clear()
  removeStrayPrefs()
}

export const liveApps = () => [...live]

export function bloodBin() {
  if (process.env.BLOOD) return process.env.BLOOD
  if (spawnSync('blood', ['--version']).status === 0) return 'blood'
  const home = path.join(os.homedir(), '.blood/bin/blood')
  if (fs.existsSync(home)) return home
  return null
}
