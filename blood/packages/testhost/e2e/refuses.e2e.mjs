// The test host starts only when its guard vouches for the process: every hook in place, the
// watchdog running and a fresh home of its own. Each refusal happens before any window exists.
import os from 'node:os'
import path from 'node:path'
import { test, EXIT } from '../../../scripts/lib/e2e.mjs'
import { probeEnv } from './probe.mjs'

async function refusedBefore(t, run, why) {
  t.equal(run.code, EXIT.REFUSED, 'the test host exits with its refusal code')
  t.match(run.stderr, why, 'it says why')
  t.match(run.stderr, /the guard did not vouch for this process, so nothing opens/, 'it says that nothing opens')
  t.equal(run.events, [], 'its driver never started, so no window was ever made')
}

test('the test host refuses to start with one guard hook removed', async (t) => {
  const run = await t.refused({ env: (home) => probeEnv(home, 'unhook') })
  await refusedBefore(t, run, /guard: refusing to start: -\[NSWindow orderFront:\] is not guarded/)
})

test('the test host refuses to start without the guard\'s token', async (t) => {
  const run = await t.refused({ env: (home) => probeEnv(home, 'nothread') })
  await refusedBefore(t, run, /guard: refusing to start: the watchdog thread did not start/)
})

test('the test host refuses to start with the real HOME', async (t) => {
  const real = os.homedir()
  const run = await t.refused({ env: (home) => ({ HOME: real, CFFIXED_USER_HOME: real, TMPDIR: path.join(home, 'tmp') }) })
  await refusedBefore(t, run, /guard: refusing to start: HOME is the real home folder/)
})

test('the test host refuses to start when TMPDIR is outside its home', async (t) => {
  const run = await t.refused({ env: { TMPDIR: os.tmpdir() } })
  await refusedBefore(t, run, /guard: refusing to start: TMPDIR is not inside HOME/)
})

test('app mode refuses to run a window nobody can drive', async (t) => {
  const run = await t.refused({ driver: false })
  t.equal(run.code, EXIT.NO_DRIVER, 'without descriptors 3 and 4 the test host exits before the app starts')
  t.match(run.stderr, /app needs the driver on descriptors 3 and 4/, 'it says why')
})
