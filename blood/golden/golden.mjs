// Records the answers today's TypeScript gives on the inputs of tests/unit, for the Blood port to
// match. blood/scripts/golden is the entry point; see usage() below. --check does not record: some
// unit tests race the code they test, so a fresh recording can differ by a few inputs from one run
// to the next. It calls today's code on the arguments already saved instead.
import { spawnSync } from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { MODULES } from './allowlist.mjs'
import { loadInputs } from './inputs.mjs'
import { REPO } from './serialize.mjs'

const usage = () => `usage: blood/scripts/golden [--check]

Without --check, runs mint's unit tests (tests/unit, without the live ones) once with every function in
blood/golden/allowlist.mjs wrapped, writing down each input the tests give it; then calls each
function again on every distinct input, with the clock, random numbers and ids fixed, and saves
the answers under blood/golden/answers/, one JSON file per module, plus answers/index.json with
the number of cases per function and the functions the tests never called. HTML answers are kept
as elements and text, and KaTeX as its TeX, so formatting is not compared.

To add inputs the tests do not give, write blood/golden/inputs/<module path>.mjs, for example
inputs/src/main/store/fsutil.mjs for src/main/store/fsutil.ts. Its default export maps a function
name to a list of inputs, each the list of arguments: export default { slugify: [['A b', 10], ['c']] }
calls slugify('A b', 10) and slugify('c'). They are answered after the recorded ones, by the same
code. For a schema, XSchema.safeParse takes values and XSchema.fromText one raw JSON text (a string,
or a Uint8Array for bytes that are not UTF-8); its answer "throws" when JSON.parse refuses the text.
An unknown module or function, or an input that repeats another or a recorded case, stops the run.

--check  Call today's code again on the arguments saved in blood/golden/answers, and on the inputs
         in blood/golden/inputs, into a temporary folder, and fail on any difference: a changed
         answer, constant or schema, a function added to or gone from the allowlist, or an extra
         input added or removed. It does not run the unit tests, so it does not notice inputs
         they started or stopped giving; run blood/scripts/golden for that. A changed answer
         means today's app changed; regenerate and get the change reviewed.

A few unit tests race the code they test, so a fresh recording can differ from the last in a
case that has nothing to do with your change. If one moves, run blood/scripts/golden again.

Needs Node 22 or newer and the repository's npm packages (npm ci --ignore-scripts).
Never edits src/ or tests/. Exit: 0 done or no difference, 1 a difference or a failed run, 2 usage.
`

const SAVED = path.join(REPO, 'blood/golden/answers')
const VITEST = path.join(REPO, 'node_modules/vitest/vitest.mjs')

function vitest(config, env) {
  const r = spawnSync(process.execPath, [VITEST, 'run', '--config', config], {
    cwd: REPO,
    stdio: ['ignore', 'pipe', 'pipe'],
    encoding: 'utf8',
    env: { ...process.env, ...env, TZ: 'UTC', LANG: 'en_US.UTF-8', LC_ALL: 'en_US.UTF-8' }
  })
  if (r.status !== 0) {
    process.stdout.write(r.stdout + r.stderr)
    throw new Error('vitest --config ' + path.relative(REPO, config) + ' failed (exit ' + r.status + ')')
  }
}

function files(dir, base = dir) {
  if (!fs.existsSync(dir)) return []
  return fs
    .readdirSync(dir, { withFileTypes: true })
    .flatMap((e) => (e.isDirectory() ? files(path.join(dir, e.name), base) : [path.relative(base, path.join(dir, e.name))]))
    .sort()
}

function index(out) {
  const modules = {},
    uncalled = []
  let cases = 0,
    functions = 0
  for (const m of MODULES) {
    const file = JSON.parse(fs.readFileSync(path.join(out, m.path.replace(/\.tsx?$/, '.json')), 'utf8'))
    modules[m.path] = { constants: Object.keys(file.constants).length, functions: {} }
    for (const [name, f] of Object.entries(file.functions)) {
      modules[m.path].functions[name] = f.cases.length
      cases += f.cases.length
      functions++
      if (!f.cases.length) uncalled.push(m.path + '#' + name)
    }
  }
  const summary = { functions, cases, uncalled, modules }
  fs.writeFileSync(path.join(out, 'index.json'), JSON.stringify(summary, null, 1) + '\n')
  return summary
}

// Which answers changed, each with the first place it differs, short enough to read in a CI log.
function explain(savedFile, newFile) {
  const a = JSON.parse(fs.readFileSync(savedFile, 'utf8')),
    b = JSON.parse(fs.readFileSync(newFile, 'utf8'))
  const show = (x) => JSON.stringify(x) ?? 'nothing'
  const where = (x, y) => {
    let i = 0
    while (i < x.length && x[i] === y[i]) i++
    const cut = (t) => t.slice(Math.max(0, i - 60), i + 80)
    return 'was …' + cut(x) + '… now …' + cut(y) + '…'
  }
  const lines = []
  for (const k of new Set([...Object.keys(a.constants ?? {}), ...Object.keys(b.constants ?? {})]))
    if (show(a.constants?.[k]) !== show(b.constants?.[k])) lines.push('  constant ' + k + ': ' + where(show(a.constants?.[k]), show(b.constants?.[k])))
  for (const k of new Set([...Object.keys(a.functions ?? {}), ...Object.keys(b.functions ?? {})])) {
    const x = a.functions?.[k]?.cases ?? [],
      y = b.functions?.[k]?.cases ?? []
    if (!a.functions?.[k] || !b.functions?.[k]) lines.push('  ' + k + ': ' + (a.functions?.[k] ? 'gone' : 'new'))
    else if (x.length !== y.length) lines.push('  ' + k + ': ' + x.length + ' cases, now ' + y.length)
    for (let i = 0; i < Math.min(x.length, y.length); i++) if (show(x[i]) !== show(y[i])) lines.push('  ' + k + ' case ' + (i + 1) + ': ' + where(show(x[i]), show(y[i])))
  }
  return (lines.length > 20 ? [...lines.slice(0, 20), '  and ' + (lines.length - 20) + ' more'] : lines).join('\n')
}

export async function golden(argv) {
  const check = argv.includes('--check')
  await loadInputs()
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'mint-golden-'))
  try {
    const rec = path.join(work, 'calls')
    fs.mkdirSync(rec)
    if (!check) vitest(path.join(REPO, 'blood/golden/record.config.mjs'), { GOLDEN_RECORD_DIR: rec })
    const out = check ? path.join(work, 'answers') : SAVED
    fs.rmSync(out, { recursive: true, force: true })
    fs.mkdirSync(out, { recursive: true })
    vitest(path.join(REPO, 'blood/golden/replay.config.mjs'), { GOLDEN_RECORD_DIR: rec, GOLDEN_OUT: out, ...(check ? { GOLDEN_SAVED: SAVED } : {}) })
    const s = index(out)
    console.log('golden: ' + s.functions + ' functions, ' + s.cases + ' cases, ' + MODULES.length + ' modules')
    console.log('golden: called zero times (' + s.uncalled.length + '): ' + (s.uncalled.join(', ') || 'none'))
    if (!check) {
      console.log('golden: wrote ' + path.relative(REPO, SAVED))
      return 0
    }
    const want = files(SAVED),
      got = files(out)
    const diffs = []
    for (const f of new Set([...want, ...got])) {
      if (!want.includes(f)) diffs.push('new ' + f)
      else if (!got.includes(f)) diffs.push('gone ' + f)
      else if (!fs.readFileSync(path.join(SAVED, f)).equals(fs.readFileSync(path.join(out, f)))) diffs.push('changed ' + f + '\n' + explain(path.join(SAVED, f), path.join(out, f)))
    }
    for (const d of diffs) console.log(d)
    console.log(diffs.length ? 'golden --check: ' + diffs.length + ' file(s) differ from blood/golden/answers; run blood/scripts/golden and review the change' : 'golden --check: no difference')
    return diffs.length ? 1 : 0
  } finally {
    fs.rmSync(work, { recursive: true, force: true })
  }
}

const argv = process.argv.slice(2)
if (argv.includes('-h') || argv.includes('--help')) {
  console.log(usage())
  process.exit(0)
}
const unknown = argv.filter((a) => a !== '--check')
if (unknown.length) {
  console.error('golden: unknown argument ' + unknown[0] + '\n' + usage())
  process.exit(2)
}
try {
  process.exit(await golden(argv))
} catch (e) {
  console.error('golden: ' + e.message)
  process.exit(1)
}
