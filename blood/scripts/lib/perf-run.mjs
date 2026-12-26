// The performance runner behind blood/scripts/perf: finds the scenarios, builds the test host,
// runs each chosen scenario RUNS times, one run at a time, and prints every sample with its median,
// range, unit and budget, and what the figures depend on: the machine, the commit, the load and
// any other build running beside it. It shares the scenario search, the build and the cleanup on
// Ctrl-C with scripts/e2e.
import { execFileSync, spawnSync } from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { pathToFileURL } from 'node:url'
import { Usage, build, scenarioFiles } from './e2e-run.mjs'
import { Context, NoGpu, loadingFile, median, registeredScenarios } from './perf.mjs'
import { App, BLOOD_DIR, TESTHOST, closeAll } from './testhost.mjs'

export const RUNS = 5

export const usage = () => `usage: blood/scripts/perf SCENARIO... [-k TEXT]... [--json FILE] [--timeout SEC] [--no-build] [--list]

Measures performance scenarios: files named blood/app/perf/<name>.perf.mjs and
blood/packages/*/perf/<name>.perf.mjs (see blood/scripts/lib/perf.mjs for how to write one).
Each chosen scenario runs ${RUNS} times, one run at a time, each with fresh test hosts whose guard
keeps every window off screen, after one launch of the test host that is not counted, so the
check macOS makes the first time a just-built binary runs stays out of the samples. It prints JSON on stdout: every sample of every figure with its
median, range, unit and budget; the machine and its cores; the commit; the load average around
each run; any other build that was running, which makes the figures provisional; and whether
this run held the build lock. Progress goes to stderr.

  SCENARIO       a scenario's name, the file name without .perf.mjs, such as start-empty
  -k TEXT        also run scenarios whose title contains TEXT, such as a registry id
  --json FILE    also write the JSON to FILE, for blood/scripts/verify
  --timeout SEC  each run's time limit (default: 120; a scenario may set its own)
  --no-build     reuse blood/out/mint-testhost
  --list         print the scenarios and run none

A scenario passes when all ${RUNS} runs gave every figure it reports and each budgeted median is
within its budget. Env: BLOOD (default: blood on PATH, then ~/.blood/bin/blood).
Exit: 0 every chosen scenario passed, 1 a run failed, a figure had no samples, a median was over
      budget or a scenario did not load, 2 usage or no scenario matched, 10 no Metal device.
`

function parse(argv) {
  const o = { names: [], filters: [], json: null, timeout: 120, build: true, list: false }
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i]
    const value = () => {
      const v = argv[++i]
      if (v === undefined || v.startsWith('--')) throw new Usage(a + ' needs a value')
      return v
    }
    if (a === '-k') o.filters.push(value())
    else if (a === '--json') o.json = path.resolve(value())
    else if (a === '--timeout') {
      const v = value()
      if (!/^[1-9][0-9]{0,4}$/.test(v)) throw new Usage('--timeout must be a whole number of seconds')
      o.timeout = Number(v)
    } else if (a === '--no-build') o.build = false
    else if (a === '--list') o.list = true
    else if (/^[a-z0-9][a-z0-9-]*$/.test(a)) o.names.push(a)
    else throw new Usage('unknown argument ' + JSON.stringify(a))
  }
  if (!o.list && !o.names.length && !o.filters.length) throw new Usage('name a scenario, such as start-empty, or give -k')
  return o
}

const rel = (f) => path.relative(BLOOD_DIR, f)
const nameOfFile = (f) => path.basename(f).replace(/\.perf\.mjs$/, '')
const sh = (cmd, args) => {
  const r = spawnSync(cmd, args, { encoding: 'utf8' })
  return r.status === 0 ? r.stdout.trim() : ''
}

export function machine() {
  const sysctl = (k) => sh('sysctl', ['-n', k])
  const num = (k) => (sysctl(k) === '' ? null : Number(sysctl(k)))
  const os_version = sh('sw_vers', ['-productVersion'])
  return {
    model: sysctl('hw.model') || os.arch(),
    cpu: sysctl('machdep.cpu.brand_string') || os.cpus()[0]?.model || '',
    cores: os.cpus().length,
    performance_cores: num('hw.perflevel0.physicalcpu'),
    efficiency_cores: num('hw.perflevel1.physicalcpu'),
    memory_gib: Math.round(os.totalmem() / 2 ** 30),
    os: os_version ? 'macOS ' + os_version + ' (' + sh('sw_vers', ['-buildVersion']) + ')' : os.type() + ' ' + os.release(),
    node: process.version
  }
}

function commit() {
  try {
    const root = execFileSync('git', ['-C', BLOOD_DIR, 'rev-parse', '--show-toplevel'], { encoding: 'utf8' }).trim()
    const dirty = execFileSync('git', ['-C', root, 'status', '--porcelain', '--untracked-files=no'], { encoding: 'utf8' }).trim()
    return { commit: execFileSync('git', ['-C', root, 'rev-parse', 'HEAD'], { encoding: 'utf8' }).trim(), dirty: dirty ? dirty.split('\n') : [] }
  } catch {
    return { commit: null, dirty: [] }
  }
}

// Every process on the machine, with its parent and full command line.
function processes() {
  const out = sh('ps', ['-axww', '-o', 'pid=,ppid=,command='])
  return out
    .split('\n')
    .map((l) => /^\s*(\d+)\s+(\d+)\s+(.*)$/.exec(l))
    .filter(Boolean)
    .map((m) => ({ pid: Number(m[1]), ppid: Number(m[2]), command: m[3] }))
}

// The build lock this run sits under, when an ancestor is lockf holding it.
export function heldLock(list = processes()) {
  const by = new Map(list.map((p) => [p.pid, p]))
  for (let p = by.get(process.ppid), n = 0; p && n < 64; p = by.get(p.ppid), n++) {
    const m = /(?:^|\/)lockf\s+(?:-[a-z]+\s+)*(?:-t\s+\d+\s+)?(\S+)/.exec(p.command)
    if (m) return m[1]
  }
  return null
}

// Builds and test runs that compete with the measured app for the CPU, by what they run. This
// run and its own children are left out.
// This run, its children and its ancestors (lockf, verify) are left out.
const BUILD = /(?:^|\/)(blood|clang|clang\+\+|ld|ld64|swift|swiftc|swift-frontend|rustc|cargo|xcodebuild|tsc|esbuild|electron-vite|vite|mint-testhost|mint-probe|mint)$/
const RUNNER = /scripts\/lib\/(e2e|perf)-cli\.mjs|parity\/verify\.mjs|electron-vite|playwright/

export function otherBuilds(list = processes()) {
  const by = new Map(list.map((p) => [p.pid, p]))
  const mine = new Set([process.pid])
  let grew = true
  while (grew) {
    grew = false
    for (const p of list) if (!mine.has(p.pid) && mine.has(p.ppid)) (mine.add(p.pid), (grew = true))
  }
  for (let p = by.get(process.ppid), n = 0; p && n < 64; p = by.get(p.ppid), n++) mine.add(p.pid)
  return list.filter((p) => !mine.has(p.pid) && (BUILD.test(p.command.split(/\s+/)[0]) || RUNNER.test(p.command))).map((p) => ({ pid: p.pid, command: p.command.slice(0, 160) }))
}

const round = (x, d = 1) => Math.round(x * 10 ** d) / 10 ** d

export function summarize(units, budget, samples) {
  const metrics = {}
  for (const [k, unit] of Object.entries(units)) {
    const xs = samples.map((s) => s[k]).filter((x) => typeof x === 'number' && Number.isFinite(x))
    const m = { unit, budget: budget[k] ?? null, samples: xs.map((x) => round(x)), median: null, range: null, within: null }
    if (xs.length) {
      m.median = round(median(xs))
      m.range = [round(Math.min(...xs)), round(Math.max(...xs))]
      if (m.budget !== null) m.within = median(xs) <= m.budget
    }
    metrics[k] = m
  }
  return metrics
}

// A figure a run returns is a number, or an object whose mib is one (footprint's shape).
const figure = (v) => (typeof v === 'number' ? v : v && typeof v.mib === 'number' ? v.mib : undefined)

async function runOnce(s, limitS) {
  const ctx = new Context()
  const started = Date.now()
  const limit = (s.timeout ?? limitS) * 1000
  const r = { ok: true, ms: 0, values: {}, detail: '', load: { before: os.loadavg().map((x) => round(x, 2)) }, builds: otherBuilds() }
  let timer
  try {
    const got = await Promise.race([
      Promise.resolve().then(() => s.run(ctx)),
      new Promise((_, reject) => (timer = setTimeout(() => reject(new Error('timed out after ' + limit / 1000 + ' s')), limit)))
    ])
    for (const k of Object.keys(s.units)) {
      const v = figure(got?.[k])
      if (v !== undefined && Number.isFinite(v)) r.values[k] = v
    }
    for (const [k, v] of Object.entries(got ?? {})) if (v && typeof v === 'object' && v.processes) r.processes = { ...(r.processes ?? {}), [k]: v.processes }
  } catch (e) {
    r.ok = false
    r.noGpu = e instanceof NoGpu
    r.detail = (e?.constructor === Error || e instanceof NoGpu ? e.message : (e?.stack ?? String(e))).split('\n').slice(0, 12).join('\n')
    for (const app of ctx.apps) if (app.stderr.trim()) r.detail += '\nstderr of test host ' + app.pid + ':\n' + app.stderr.trim().split('\n').slice(-8).join('\n')
  } finally {
    clearTimeout(timer)
  }
  r.builds = [...r.builds, ...otherBuilds()].filter((b, i, all) => all.findIndex((x) => x.pid === b.pid) === i)
  await ctx.close()
  r.load.after = os.loadavg().map((x) => round(x, 2))
  r.ms = Date.now() - started
  if (ctx.notes.length) r.notes = ctx.notes
  return r
}

// macOS checks a binary the first time it runs, which held the first launch after a build back
// by about half a second here. One launch to its first frame, not counted, keeps that out of the
// samples, as the Electron baseline left out its binary's first launch. Its figures are reported.
async function warmUp() {
  if (!fs.existsSync(TESTHOST)) return { ok: false, detail: 'no test host binary at ' + rel(TESTHOST) }
  const app = new App()
  try {
    await app.ready
    const end = Date.now() + 15000
    for (;;) {
      const s = await app.send('startup')
      if (s.frames.length)
        return { ok: true, first_frame_ms: round(s.frames[0].t - s.process_start), before_guard_ms: round(s.before_guard - s.process_start), guard_ms: round(s.after_guard - s.before_guard) }
      if (Date.now() > end) return { ok: false, detail: 'no frame within 15 s' }
      await new Promise((r) => setTimeout(r, 50))
    }
  } catch (e) {
    return { ok: false, noGpu: e instanceof NoGpu, detail: e.message.split('\n')[0] }
  } finally {
    await app.close()
  }
}

async function measure(s, o) {
  const result = { name: s.title, scenario: nameOfFile(s.file), file: rel(s.file), status: 'passed', detail: '', runs: [], metrics: {}, other_builds: [], provisional: false }
  const samples = []
  process.stderr.write('perf: ' + result.scenario + ' warm-up launch, not counted\n')
  result.warm_up = await warmUp()
  for (let i = 0; i < RUNS; i++) {
    process.stderr.write('perf: ' + result.scenario + ' run ' + (i + 1) + ' of ' + RUNS + '\n')
    const r = await runOnce(s, o.timeout)
    result.runs.push({
      run: i + 1,
      ok: r.ok,
      ms: r.ms,
      values: Object.fromEntries(Object.entries(r.values).map(([k, v]) => [k, round(v)])),
      load: r.load,
      ...(r.detail ? { detail: r.detail } : {}),
      ...(r.processes ? { processes: r.processes } : {}),
      ...(r.notes ? { notes: r.notes } : {})
    })
    for (const b of r.builds) if (!result.other_builds.some((x) => x.pid === b.pid)) result.other_builds.push(b)
    if (r.noGpu) {
      Object.assign(result, { status: 'no gpu', detail: r.detail.split('\n')[0] })
      break
    }
    samples.push(r.values)
    if (!r.ok && result.status === 'passed') Object.assign(result, { status: 'failed', detail: 'run ' + (i + 1) + ': ' + r.detail })
  }
  result.metrics = summarize(s.units, s.budget, samples)
  result.provisional = result.other_builds.length > 0
  if (result.status === 'passed') {
    const short = Object.entries(result.metrics).filter(([, m]) => m.samples.length < RUNS)
    const over = Object.entries(result.metrics).filter(([, m]) => m.within === false)
    if (short.length) Object.assign(result, { status: 'no samples', detail: short.map(([k, m]) => k + ' has ' + m.samples.length + ' of ' + RUNS + ' samples').join('; ') })
    else if (over.length)
      Object.assign(result, { status: 'over budget', detail: over.map(([k, m]) => k + ' median ' + m.median + ' ' + m.unit + ' is over its budget of ' + m.budget + ' ' + m.unit).join('; ') })
  }
  return result
}

export async function main(argv) {
  const o = parse(argv)
  const files = scenarioFiles(BLOOD_DIR, 'perf')
  const list = processes()
  const report = { runner: 'perf', runs: RUNS, ...commit(), machine: machine(), lock: heldLock(list), build: null, tests: [], refused: [] }
  const write = () => {
    const text = JSON.stringify(report, null, 1) + '\n'
    if (o.json) fs.writeFileSync(o.json, text)
    process.stdout.write(text)
  }
  for (const f of files) {
    loadingFile(f)
    const before = registeredScenarios().length
    try {
      await import(pathToFileURL(f).href)
      const added = registeredScenarios().length - before
      if (added !== 1) report.refused.push({ file: rel(f), detail: 'a scenario file registers exactly one scenario; this one registered ' + added })
    } catch (e) {
      report.refused.push({ file: rel(f), detail: (e?.stack ?? String(e)).split('\n').slice(0, 4).join(' | ') })
    }
  }
  loadingFile(null)
  const refusedFiles = new Set(report.refused.map((r) => r.file))
  const all = registeredScenarios().filter((s) => !refusedFiles.has(rel(s.file)))
  if (o.list) {
    for (const s of all) console.log(nameOfFile(s.file) + ': ' + s.title + '  (' + rel(s.file) + ')')
    for (const r of report.refused) console.log('FAIL did not load ' + r.file + ': ' + r.detail)
    return report.refused.length ? 1 : 0
  }
  const refusedNames = new Set([...refusedFiles].map(nameOfFile))
  for (const n of o.names)
    if (!all.some((s) => nameOfFile(s.file) === n) && !refusedNames.has(n)) throw new Usage('no scenario named ' + n + '; there are: ' + (all.map((s) => nameOfFile(s.file)).join(', ') || 'none'))
  const chosen = all.filter((s) => o.names.includes(nameOfFile(s.file)) || o.filters.some((k) => s.title.includes(k)))
  for (const r of report.refused) process.stderr.write('FAIL    did not load ' + r.file + ': ' + r.detail + '\n')
  if (!chosen.length) {
    process.stderr.write('perf: no scenario matches ' + o.filters.map((k) => JSON.stringify(k)).join(', ') + '\n')
    write()
    return report.refused.length ? 1 : 2
  }
  if (o.build) {
    report.build = build()
    if (!report.build.ok) {
      process.stderr.write('FAIL    ' + report.build.detail + '\n')
      write()
      return 1
    }
  }
  for (const s of chosen) {
    const r = await measure(s, o)
    report.tests.push(r)
    const figures = Object.entries(r.metrics)
      .map(([k, m]) => k + ' ' + (m.median ?? '-') + ' ' + m.unit + (m.budget !== null ? ' (budget ' + m.budget + ')' : ''))
      .join(', ')
    process.stderr.write(
      (r.status === 'passed' ? 'ok      ' : 'FAIL    ') +
        r.scenario +
        ': ' +
        figures +
        (r.provisional ? '; provisional, other builds ran' : '') +
        (r.status !== 'passed' ? '\n        ' + r.status + ': ' + r.detail : '') +
        '\n'
    )
  }
  await closeAll()
  write()
  const bad = report.tests.filter((r) => r.status !== 'passed' && r.status !== 'no gpu').length + report.refused.length
  if (bad) return 1
  if (report.tests.some((r) => r.status === 'no gpu')) return 10
  return 0
}
