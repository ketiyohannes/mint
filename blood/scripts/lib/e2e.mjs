// What an end-to-end scenario imports. A scenario is a file named *.e2e.mjs under blood/app/e2e/
// or blood/packages/<name>/e2e/ that registers its tests with test():
//
//   import { test } from '../../scripts/lib/e2e.mjs'
//   test('[F-032.3] the test host runs a real window that is never shown', async (t) => {
//     const app = await t.launch()
//     await app.click('Next')
//     t.ok((await app.windows()).onscreen === 0, 'nothing is on screen')
//   })
//
// A name carries a registry id in brackets only when the test proves that whole part. Each test
// runs on its own, with its own test host processes and homes, all ended when it ends. A test
// that ends without asserting anything fails. blood/scripts/e2e runs them; see its --help.
import { isDeepStrictEqual, inspect } from 'node:util'
import { App, BLOOD_DIR, TESTHOST, freshHome, homeEnv, launch, EXIT, NoGpu, nameOf, outline } from './testhost.mjs'

export { App, BLOOD_DIR, TESTHOST, freshHome, homeEnv, EXIT, NoGpu, nameOf, outline }

const registered = []
let loading = null

// Registers a test of the file being loaded. opts.timeout is its time limit in seconds; opts.skip
// a reason to leave it out, which the runner reports as skipped.
export function test(name, fn, opts = {}) {
  if (typeof name !== 'string' || !name.trim()) throw new Error('a test needs a name')
  if (typeof fn !== 'function') throw new Error('test ' + JSON.stringify(name) + ' needs a function')
  registered.push({ name, fn, file: loading, timeout: opts.timeout, skip: opts.skip })
}

export function loadingFile(file) {
  loading = file
}

export const registeredTests = () => registered

export class Failure extends Error {}

const show = (v) => inspect(v, { depth: 6, breakLength: 120 })

// What a test function receives: launch(), the assertions, and log().
export class Context {
  constructor(name) {
    this.name = name
    this.asserts = 0
    this.apps = []
    this.notes = []
  }

  async launch(opts) {
    const app = new App(opts)
    this.apps.push(app)
    await app.ready
    return app
  }

  // A test host that must refuse to start: its exit code and stderr, once it has exited.
  async refused(opts, ms = 30000) {
    const app = new App(opts)
    this.apps.push(app)
    app.ready.catch(() => {})
    let timer
    const code = await Promise.race([app.exited, new Promise((r) => (timer = setTimeout(() => r(null), ms)))])
    clearTimeout(timer)
    if (code === null) throw new Failure('the test host was still running after ' + ms / 1000 + ' s; it should have refused to start')
    return { code: app.exitCode, signal: app.signal, stderr: app.stderr, events: app.events, home: app.home }
  }

  log(...parts) {
    this.notes.push(parts.map((p) => (typeof p === 'string' ? p : show(p))).join(' '))
  }

  pass(what) {
    this.asserts++
    return what
  }

  ok(value, what = 'expected a true value') {
    this.asserts++
    if (!value) throw new Failure(what + ': got ' + show(value))
  }

  equal(got, want, what = 'values differ') {
    this.asserts++
    if (!isDeepStrictEqual(got, want)) throw new Failure(what + ':\n  got  ' + show(got) + '\n  want ' + show(want))
  }

  match(text, re, what = 'text does not match') {
    this.asserts++
    if (typeof text !== 'string' || !re.test(text)) throw new Failure(what + ': ' + show(text) + ' does not match ' + re)
  }

  // The promise must reject with a message matching re.
  async rejects(promise, re, what = 'expected a refusal') {
    this.asserts++
    try {
      const v = await promise
      throw new Failure(what + ': it succeeded with ' + show(v))
    } catch (e) {
      if (e instanceof Failure) throw e
      if (!re.test(e.message)) throw new Failure(what + ': ' + show(e.message) + ' does not match ' + re)
      return e
    }
  }
}

export { launch }
