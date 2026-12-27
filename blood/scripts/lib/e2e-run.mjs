// The end-to-end runner behind blood/scripts/e2e: finds the scenarios, builds the test host, runs
// each test with its own processes and homes under a time limit, and ends every process it
// started and removes every home it made, also after a time limit or Ctrl-C.
import { spawnSync } from 'node:child_process'
import fs from 'node:fs'
import path from 'node:path'
import { pathToFileURL } from 'node:url'
import { Context, Failure, NoGpu, loadingFile, registeredTests } from './e2e.mjs'
import { BLOOD_DIR, bloodBin, closeAll, killAllNow, liveApps, outline } from './testhost.mjs'

export const usage = () => `usage: blood/scripts/e2e [-k TEXT]... [--timeout SEC] [--json FILE] [--no-build] [--list] [FILE.e2e.mjs...]

Runs the end-to-end scenarios: every test registered by blood/app/e2e/*.e2e.mjs and
blood/packages/*/e2e/*.e2e.mjs (see blood/scripts/lib/e2e.mjs for how to write one). Each test
gets its own test host processes and fresh homes; the app runs in a real window the test host's
guard keeps off screen. Nothing else is opened, and nothing is left running or on disk.

  -k TEXT        run only tests whose name contains TEXT; give it again to add more
  --timeout SEC  each test's time limit (default: 60; a test may set its own)
  --json FILE    also write the results as JSON, for blood/scripts/verify
  --no-build     reuse blood/out/mint-testhost
  --list         print the tests that would run, and run none
  FILE.e2e.mjs   load only these scenario files instead of finding them

On a failure it prints the accessibility tree of the test's running apps and each test host's
stderr. Env: BLOOD (default: blood on PATH, then ~/.blood/bin/blood).
Exit: 0 every test passed, 1 a test failed, ended without asserting, or a scenario did not load,
      2 usage or no test matched, 10 no Metal device (and nothing else failed).
`

export class Usage extends Error {}

function parse(argv) {
  const o = { filters: [], timeout: 60, json: null, build: true, list: false, files: [] }
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i]
    const value = () => {
      const v = argv[++i]
      if (v === undefined || v.startsWith('--')) throw new Usage(a + ' needs a value')
      return v
    }
    if (a === '-k') o.filters.push(value())
    else if (a === '--timeout') {
      const v = value()
      if (!/^[1-9][0-9]{0,4}$/.test(v)) throw new Usage('--timeout must be a whole number of seconds')
      o.timeout = Number(v)
    } else if (a === '--json') o.json = path.resolve(value())
    else if (a === '--no-build') o.build = false
    else if (a === '--list') o.list = true
    else if (!a.startsWith('-') && a.endsWith('.e2e.mjs')) {
      if (!fs.existsSync(a)) throw new Usage('no scenario file ' + a)
      o.files.push(path.resolve(a))
    } else throw new Usage('unknown argument ' + JSON.stringify(a))
  }
  return o
}

// kind is e2e or perf: app/<kind>/*.<kind>.mjs, then packages/*/<kind>/*.<kind>.mjs.
export function scenarioFiles(dir = BLOOD_DIR, kind = 'e2e') {
  const files = []
  const add = (d) => {
    if (!fs.existsSync(d)) return
    for (const f of fs.readdirSync(d).sort()) if (f.endsWith('.' + kind + '.mjs')) files.push(path.join(d, f))
  }
  add(path.join(dir, 'app', kind))
  const pkgs = path.join(dir, 'packages')
  if (fs.existsSync(pkgs)) for (const p of fs.readdirSync(pkgs).sort()) add(path.join(pkgs, p, kind))
  return files
}

export function build() {
  if (!fs.existsSync(path.join(BLOOD_DIR, 'packages/testhost/package.blood'))) return { ok: true, detail: 'no test host package here; nothing to build' }
  const blood = bloodBin()
  if (!blood) return { ok: false, detail: 'blood not found; install 0.0.22 or set BLOOD' }
  fs.mkdirSync(path.join(BLOOD_DIR, 'out'), { recursive: true })
  const r = spawnSync(blood, ['build', 'testhost.main', '-o', 'out/mint-testhost'], { cwd: BLOOD_DIR, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] })
  if (r.status !== 0) return { ok: false, detail: 'building testhost.main failed: ' + ((r.stderr || '') + (r.stdout || '')).trim().split('\n').slice(-12).join('\n') }
  return { ok: true, detail: (r.stdout || '').trim() }
}

const rel = (f) => path.relative(BLOOD_DIR, f)

// What a failed test leaves to read: each running app's tree and every test host's stderr.
async function evidence(ctx) {
  const parts = []
  for (const app of ctx.apps) {
    if (app.exitCode === undefined && app.signal === undefined) {
      try {
        parts.push('accessibility tree of test host ' + app.pid + ':\n' + outline(await app.send('tree', {}, 3000).then((r) => r.windows)))
      } catch (e) {
        parts.push('test host ' + app.pid + ' gave no tree: ' + e.message.split('\n')[0])
      }
    } else parts.push('test host ' + app.pid + ' exited with ' + (app.exitCode ?? app.signal))
    parts.push('stderr of test host ' + app.pid + ':\n' + (app.stderr.trim() || '(empty)'))
  }
  return parts.join('\n')
}

async function runOne(t, limitS) {
  const ctx = new Context(t.name)
  const started = Date.now()
  const result = { name: t.name, file: rel(t.file), status: 'passed', asserts: 0, ms: 0, detail: '' }
  if (t.skip) return { ...result, status: 'skipped', detail: String(t.skip) }
  const limit = (t.timeout ?? limitS) * 1000
  let timer
  try {
    await Promise.race([Promise.resolve().then(() => t.fn(ctx)), new Promise((_, reject) => (timer = setTimeout(() => reject(new Failure('timed out after ' + limit / 1000 + ' s')), limit)))])
    if (ctx.asserts === 0) Object.assign(result, { status: 'empty', detail: 'the test ended without asserting anything' })
  } catch (e) {
    if (e instanceof NoGpu) Object.assign(result, { status: 'no gpu', detail: e.message.split('\n')[0] })
    // A library error says what went wrong in its message; anything else is a bug in the scenario.
    else Object.assign(result, { status: 'failed', detail: e instanceof Failure || e?.constructor === Error ? e.message : (e?.stack ?? String(e)) })
  } finally {
    clearTimeout(timer)
  }
  if (result.status === 'failed' || result.status === 'empty') result.evidence = await evidence(ctx)
  await closeAll()
  result.asserts = ctx.asserts
  result.ms = Date.now() - started
  if (ctx.notes.length) result.notes = ctx.notes
  return result
}

export async function main(argv) {
  const o = parse(argv)
  const files = o.files.length ? o.files : scenarioFiles()
  const report = { runner: 'e2e', build: null, tests: [], refused: [] }
  const write = () => o.json && fs.writeFileSync(o.json, JSON.stringify(report, null, 1) + '\n')

  for (const f of files) {
    loadingFile(f)
    try {
      await import(pathToFileURL(f).href)
    } catch (e) {
      report.refused.push({ file: rel(f), detail: (e?.stack ?? String(e)).split('\n').slice(0, 4).join(' | ') })
    }
  }
  loadingFile(null)
  const all = registeredTests()
  const chosen = all.filter((t) => !o.filters.length || o.filters.some((k) => t.name.includes(k)))
  if (o.list) {
    for (const t of chosen) console.log(rel(t.file) + ': ' + t.name)
    for (const r of report.refused) console.log('FAIL did not load ' + r.file + ': ' + r.detail)
    return report.refused.length ? 1 : 0
  }
  for (const r of report.refused) console.log('FAIL    did not load ' + r.file + ': ' + r.detail)
  if (!chosen.length) {
    console.log('e2e: no test matches' + (o.filters.length ? ' ' + o.filters.map((k) => JSON.stringify(k)).join(', ') : '') + ' in ' + files.length + ' scenario file(s)')
    write()
    return report.refused.length ? 1 : 2
  }
  if (o.build) {
    report.build = build()
    if (!report.build.ok) {
      console.log('FAIL    ' + report.build.detail)
      write()
      return 1
    }
  }
  for (const t of chosen) {
    const r = await runOne(t, o.timeout)
    report.tests.push(r)
    const mark = r.status === 'passed' ? 'ok      ' : r.status === 'skipped' ? 'skip    ' : 'FAIL    '
    console.log(
      mark +
        r.name +
        '  (' +
        r.file +
        ', ' +
        r.ms +
        ' ms, ' +
        r.asserts +
        ' assert' +
        (r.asserts === 1 ? '' : 's') +
        ')' +
        (r.status !== 'passed' ? '\n        ' + r.status + ': ' + r.detail.split('\n').join('\n        ') : '')
    )
    if (r.evidence) console.log('        ' + r.evidence.split('\n').join('\n        '))
    for (const n of r.notes ?? []) console.log('        note: ' + n)
  }
  write()
  const count = (s) => report.tests.filter((r) => r.status === s).length
  const bad = count('failed') + count('empty') + report.refused.length
  const noGpu = count('no gpu')
  console.log(
    (bad || noGpu ? 'FAIL ' : 'ok ') +
      'e2e: ' +
      count('passed') +
      ' passed, ' +
      bad +
      ' failed' +
      (count('skipped') ? ', ' + count('skipped') + ' skipped' : '') +
      (noGpu ? ', ' + noGpu + ' without a Metal device' : '')
  )
  if (bad) return 1
  if (noGpu) return 10
  return 0
}

// Ctrl-C, a kill or a crash of the runner still ends every test host and removes every home.
function cleanExit(code) {
  killAllNow()
  process.exit(code)
}

// The entry point of scripts/e2e, and of scripts/perf with its own name, usage and main.
export async function cli(argv, { name = 'e2e', help = usage, run = main } = {}) {
  process.on('SIGINT', () => cleanExit(130))
  process.on('SIGTERM', () => cleanExit(143))
  process.on('SIGHUP', () => cleanExit(129))
  process.on('exit', () => killAllNow())
  let code
  try {
    if (argv.includes('-h') || argv.includes('--help')) {
      console.log(help())
      code = 0
    } else code = await run(argv)
  } catch (e) {
    if (!(e instanceof Usage)) {
      console.error(e?.stack ?? String(e))
      cleanExit(1)
    }
    console.error(name + ': ' + e.message)
    console.error(help())
    code = 2
  }
  if (liveApps().length) await closeAll()
  process.exit(code)
}
