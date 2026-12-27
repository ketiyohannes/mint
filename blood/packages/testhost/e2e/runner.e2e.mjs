// The runner itself: a test past its time limit, and a run stopped with Ctrl-C, leave no test host
// running and no home on disk.
import { spawn } from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { pathToFileURL } from 'node:url'
import { test, BLOOD_DIR } from '../../../scripts/lib/e2e.mjs'

const CLI = path.join(BLOOD_DIR, 'scripts/lib/e2e-cli.mjs')
const LIB = pathToFileURL(path.join(BLOOD_DIR, 'scripts/lib/e2e.mjs')).href

const HANGS =
  'import { test } from ' +
  JSON.stringify(LIB) +
  '\n' +
  "test('hangs with an app open', async (t) => {\n" +
  '  const app = await t.launch()\n' +
  "  console.log('LAUNCHED ' + app.pid + ' ' + app.home)\n" +
  '  await new Promise(() => {})\n' +
  '})\n'

const gone = (pid) => {
  try {
    process.kill(pid, 0)
    return false
  } catch (e) {
    return e.code === 'ESRCH'
  }
}

async function within(ms, check) {
  const end = Date.now() + ms
  while (Date.now() < end) {
    if (check()) return true
    await new Promise((r) => setTimeout(r, 50))
  }
  return check()
}

// Runs the runner on a scenario that hangs; onLaunch(child) may stop it early.
async function runHanging(args, onLaunch) {
  const dir = fs.mkdtempSync(path.join(fs.realpathSync(os.tmpdir()), 'mint-e2e-runner-'))
  try {
    const file = path.join(dir, 'hangs.e2e.mjs')
    fs.writeFileSync(file, HANGS)
    const child = spawn(process.execPath, [CLI, '--no-build', ...args, file], { cwd: BLOOD_DIR, stdio: ['ignore', 'pipe', 'pipe'] })
    let out = ''
    let launched = null
    const ready = new Promise((resolve) =>
      child.stdout.on('data', (b) => {
        out += b
        const m = /LAUNCHED (\d+) (\S+)/.exec(out)
        if (m && !launched) resolve((launched = { pid: Number(m[1]), home: m[2] }))
      })
    )
    child.stderr.on('data', (b) => (out += b))
    const exited = new Promise((resolve) => child.on('exit', (code, signal) => resolve(code ?? signal)))
    await Promise.race([ready, exited])
    if (launched && onLaunch) onLaunch(child)
    const code = await exited
    return { code, out, launched }
  } finally {
    fs.rmSync(dir, { recursive: true, force: true })
  }
}

test('a test past its time limit leaves no test host and no home behind', async (t) => {
  const r = await runHanging(['--timeout', '3'])
  t.ok(r.launched, 'the hanging test started its app: ' + r.out)
  t.equal(r.code, 1, 'the run fails')
  t.match(r.out, /failed: timed out after 3 s/, 'it says the test ran out of time')
  t.ok(await within(5000, () => gone(r.launched.pid)), 'the test host ' + r.launched.pid + ' is gone')
  t.ok(!fs.existsSync(r.launched.home), 'its home is gone')
})

test('Ctrl-C leaves no test host and no home behind', async (t) => {
  const r = await runHanging(['--timeout', '60'], (child) => child.kill('SIGINT'))
  t.ok(r.launched, 'the hanging test started its app: ' + r.out)
  t.equal(r.code, 130, 'the runner exits as Ctrl-C ends it')
  t.ok(await within(5000, () => gone(r.launched.pid)), 'the test host ' + r.launched.pid + ' is gone')
  t.ok(!fs.existsSync(r.launched.home), 'its home is gone')
})
