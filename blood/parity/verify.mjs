// Runs exactly the tests the parity registry lists for one slice, and fails naming each one that
// is missing, skipped, refused, empty, failing, listed twice, or not run on this clean commit.
// blood/scripts/verify is the entry point; see usage() below.
import { execFileSync, spawnSync } from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import { before, check, inventory, items } from './registry.mjs'

const usage = () => `usage: blood/scripts/verify SNN [--breaks] [--save FILE | --from FILE] [--root DIR]
       blood/scripts/verify --self-test

Runs every test that blood/parity/registry.json lists for slice SNN (each part whose "proves" is
SNN) and nothing else, then fails naming each listed test that:
  missing    no test carries its id
  duplicate  more than one test carries its id
  skipped    @skip or a target mismatch left it out
  refused    blood refused to build or run it
  empty      blood lint says it asserts nothing (assertless_test)
  failed     it ran and failed
  no runner  its kind has no runner yet; it fails until the slice that brings one lands
  stale      the results belong to another commit or to a dirty tree
A perf test also fails as:
  over budget  the median of a figure with a budget is over it
  no samples   a figure with a budget has fewer samples than the runs
  no budget    the scenario states no budget

Test ids. A part's test id is "<item>.<n>", such as F-027.1, and the test that proves it carries
the id in brackets in its own name, so the name is the only list:
  test "[F-027.1] a command naming no known class is refused and changes nothing" { ... }
Each id belongs to exactly one test. Names, not file places, decide; a test can live in any package.

Runners. A part's kind maps to a runner in the registry's "kinds" table, the one place that says
which runner a kind uses and which slice brings it. Runners this script knows:
  blood-test  blood --json test --engine native -k "[id]"..., verdict cache off, plus blood --json lint
  e2e         blood/scripts/e2e --json FILE -k "[id]"..., which builds its own test host first; a test
              that ends without asserting is empty, and one with no Metal device is refused
  perf        blood/scripts/perf --json FILE -k "[id]"..., the same way; the id is in the scenario's
              title, and it passes only when every run ran and each budgeted median, worked out
              here from the samples, is within its budget
Any other runner named in the table fails its parts until it is added here. A runner script that
takes -k and --json and writes the same results file as scripts/e2e (scripts/lib/e2e-run.mjs) is
one line: RUNNERS.<name> = scriptRunner('<name>').

--breaks   Also prove each listed test catches its feature broken on purpose. A break is a small
           patch under blood/parity/breaks/, made with git diff from the repository root, whose
           text before the diff has one line "Breaks: <id> <id> ...". Each is applied in a
           throwaway copy of HEAD (git archive, with blood/.blood cloned for speed), never in the
           checkout; every named test must fail with it and pass again without it. A listed test
           that no break names is an error.
--save F   Write the results and the commit they ran on to F.
--from F   Check results saved by --save instead of running: they must be for this slice, this
           commit, a clean tree, and every test listed now. Use it for results run elsewhere.
--root D   The repository to verify (default: the one holding this script).
--self-test  Builds a fixture workspace in a temporary git repository and shows verify failing on
           each case above and passing on a clean one. Nothing is written to this repository.

Env: BLOOD (default: blood on PATH, then ~/.blood/bin/blood).
Exit: 0 every listed test passed (and, with --breaks, was broken), 1 otherwise, 2 usage.
`

const HERE = path.dirname(fileURLToPath(import.meta.url))

function bloodBin() {
  if (process.env.BLOOD) return process.env.BLOOD
  if (spawnSync('blood', ['--version']).status === 0) return 'blood'
  const home = path.join(os.homedir(), '.blood/bin/blood')
  if (fs.existsSync(home)) return home
  throw new Usage('blood not found; install 0.0.22 or set BLOOD')
}

class Usage extends Error {}

const git = (root, ...args) => execFileSync('git', ['-C', root, ...args], { encoding: 'utf8' }).trim()
const provenance = (root) => ({ commit: git(root, 'rev-parse', 'HEAD'), dirty: git(root, 'status', '--porcelain', '--untracked-files=all') })

function json(cmd, args, cwd) {
  const r = spawnSync(cmd, args, { cwd, encoding: 'utf8', maxBuffer: 1 << 28, env: { ...process.env, BLOOD_NO_VERDICT_CACHE: '1' } })
  try {
    return { report: JSON.parse(r.stdout), status: r.status }
  } catch {
    return { report: null, status: r.status, error: (r.stderr || r.stdout || '').trim().split('\n').slice(-3).join(' | ') }
  }
}

const first = (s) =>
  String(s ?? '')
    .trim()
    .split('\n')[0]
const tag = (id) => '[' + id + ']'

// blood-test: one blood test run for every listed id, then one lint run to find tests that assert nothing.
function bloodTest(ids, cwd, blood) {
  const out = Object.fromEntries(ids.map((id) => [id, { status: 'missing', detail: 'no test carries ' + tag(id) + ' in its name' }]))
  if (!ids.length) return out
  const run = json(blood, ['--json', 'test', '--engine', 'native', ...ids.flatMap((id) => ['-k', tag(id)])], cwd)
  if (!run.report) {
    for (const id of ids) out[id] = { status: 'refused', detail: 'blood test gave no report (exit ' + run.status + '): ' + run.error }
    return out
  }
  const lint = json(blood, ['--json', 'lint'], cwd).report
  const assertless = Array.isArray(lint?.findings) ? new Set(lint.findings.filter((f) => f.rule === 'assertless_test').map((f) => f.def_name)) : null
  const { choices = [], exclusions = [] } = run.report
  // When no listed test exists at all, blood refuses the -k filter itself; that names no test.
  const refusals = (run.report.refusals ?? []).filter((n) => n.why !== 'no matching tests')
  for (const id of ids) {
    const hit = (n) => String(n.name).includes(tag(id))
    const found = [
      ...choices.filter(hit).map((c) => ({ name: c.name, c })),
      ...exclusions.filter(hit).map((n) => ({ name: n.name, skipped: n.why })),
      ...refusals.filter(hit).map((n) => ({ name: n.name, refused: n.why }))
    ]
    const names = [...new Set(found.map((f) => f.name))]
    if (!names.length) continue
    if (names.length > 1) {
      out[id] = { status: 'duplicate', detail: names.length + ' tests carry ' + tag(id) + ': ' + names.join('; ') }
      continue
    }
    const name = names[0]
    const skipped = found.find((f) => f.skipped !== undefined)
    const refused = found.find((f) => f.refused !== undefined) ?? found.find((f) => f.c?.refusal)
    const c = found.find((f) => f.c)?.c
    const o = c?.observation
    if (skipped) out[id] = { status: 'skipped', name, detail: first(skipped.skipped) }
    else if (refused) out[id] = { status: 'refused', name, detail: first(refused.refused ?? refused.c.refusal) }
    else if (!o) out[id] = { status: 'refused', name, detail: 'blood picked it but never ran it' }
    else if (c.cached) out[id] = { status: 'stale', name, detail: 'a cached verdict, not a run on this tree' }
    else if (o.stop !== 'Complete' || !(o.ran > 0)) out[id] = { status: 'failed', name, detail: first(o.detail) || o.stop }
    else if (!assertless) out[id] = { status: 'refused', name, detail: 'blood lint refused the workspace, so it cannot say whether this test asserts anything' }
    else if (assertless.has(name)) out[id] = { status: 'empty', name, detail: 'blood lint: it asserts nothing (assertless_test)' }
    else out[id] = { status: 'passed', name, detail: o.ran > 1 ? o.ran + ' cases' : '' }
  }
  return out
}

// A runner script under blood/scripts/ (e2e, perf): one run for every listed id, read back from
// the results file it writes. In a throwaway copy it is the copy's own script, so the copy builds
// and runs its own test host. Gives the report, or a refusal for every id.
function runScript(name, ids, cwd, blood) {
  const script = path.join(cwd, 'scripts', name)
  if (!fs.existsSync(script)) return { refused: 'scripts/' + name + ' does not exist' }
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'mint-verify-' + name + '-'))
  try {
    const file = path.join(tmp, 'results.json')
    const r = spawnSync(script, ['--json', file, ...ids.flatMap((id) => ['-k', tag(id)])], { cwd, encoding: 'utf8', maxBuffer: 1 << 28, env: { ...process.env, BLOOD: blood } })
    let report
    try {
      report = JSON.parse(fs.readFileSync(file, 'utf8'))
    } catch {
      return { refused: 'scripts/' + name + ' wrote no results (exit ' + r.status + '): ' + (r.stderr || r.stdout || '').trim().split('\n').slice(-3).join(' | ') }
    }
    if (report.build && !report.build.ok) return { refused: first(report.build.detail) }
    return { report }
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true })
  }
}

// The one test of a runner's report that carries id, or the status saying why there is none.
function soleTest(report, id) {
  const hits = (report.tests ?? []).filter((t) => String(t.name).includes(tag(id)))
  if (!hits.length) {
    const unloaded = (report.refused ?? []).map((f) => f.file)
    return unloaded.length ? { status: 'refused', detail: 'no test carries ' + tag(id) + ', and these scenarios did not load: ' + unloaded.join(', ') } : null
  }
  if (hits.length > 1) return { status: 'duplicate', detail: hits.length + ' tests carry ' + tag(id) + ': ' + [...new Set(hits.map((t) => t.name))].join('; ') }
  return { test: hits[0] }
}

const SCRIPT_STATUS = { passed: 'passed', failed: 'failed', empty: 'empty', skipped: 'skipped' }

function scriptRunner(name) {
  return (ids, cwd, blood) => {
    const out = Object.fromEntries(ids.map((id) => [id, { status: 'missing', detail: 'no ' + name + ' test carries ' + tag(id) + ' in its name' }]))
    if (!ids.length) return out
    const { report, refused } = runScript(name, ids, cwd, blood)
    for (const id of ids) {
      if (refused) {
        out[id] = { status: 'refused', detail: refused }
        continue
      }
      const one = soleTest(report, id)
      if (!one) continue
      if (!one.test) {
        out[id] = one
        continue
      }
      const t = one.test
      const status = SCRIPT_STATUS[t.status] ?? 'refused'
      const detail =
        t.status === 'no gpu'
          ? (first(t.detail).startsWith('no Metal device') ? '' : 'no Metal device: ') + first(t.detail)
          : status === 'passed'
            ? t.asserts + ' asserts, ' + t.ms + ' ms'
            : first(t.detail)
      out[id] = { status, name: t.name, detail }
    }
    return out
  }
}

const median = (xs) => {
  const s = [...xs].sort((a, b) => a - b)
  return s.length % 2 ? s[(s.length - 1) / 2] : (s[s.length / 2 - 1] + s[s.length / 2]) / 2
}

// perf: a listed scenario passes only when every run ran and the median of each budgeted figure,
// worked out here from its samples rather than taken from the runner's verdict, is within budget.
function perfRunner(ids, cwd, blood) {
  const out = Object.fromEntries(ids.map((id) => [id, { status: 'missing', detail: 'no perf scenario carries ' + tag(id) + ' in its title' }]))
  if (!ids.length) return out
  const { report, refused } = runScript('perf', ids, cwd, blood)
  for (const id of ids) {
    if (refused) {
      out[id] = { status: 'refused', detail: refused }
      continue
    }
    const one = soleTest(report, id)
    if (!one) continue
    if (!one.test) {
      out[id] = one
      continue
    }
    const t = one.test
    const name = t.name
    if (t.status === 'no gpu') {
      out[id] = { status: 'refused', name, detail: (first(t.detail).startsWith('no Metal device') ? '' : 'no Metal device: ') + first(t.detail) }
      continue
    }
    const runs = Number(report.runs) > 0 ? Number(report.runs) : 1
    const failedRun = (t.runs ?? []).find((r) => !r.ok)
    if (t.status === 'failed' || failedRun || (t.runs ?? []).length < runs) {
      out[id] = { status: 'failed', name, detail: first(t.detail) || (failedRun ? 'run ' + failedRun.run + ' failed' : (t.runs ?? []).length + ' of ' + runs + ' runs ran') }
      continue
    }
    const budgeted = Object.entries(t.metrics ?? {}).filter(([, m]) => typeof m.budget === 'number')
    if (!budgeted.length) {
      out[id] = { status: 'no budget', name, detail: 'the scenario states no budget, so nothing can be within one' }
      continue
    }
    const short = budgeted.filter(([, m]) => !Array.isArray(m.samples) || m.samples.filter((x) => typeof x === 'number' && Number.isFinite(x)).length < runs)
    if (short.length) {
      out[id] = { status: 'no samples', name, detail: short.map(([k, m]) => k + ' has ' + (Array.isArray(m.samples) ? m.samples.length : 0) + ' of ' + runs + ' samples').join('; ') }
      continue
    }
    const figures = budgeted.map(([k, m]) => ({ k, unit: m.unit, budget: m.budget, median: median(m.samples) }))
    const over = figures.filter((f) => f.median > f.budget)
    const say = (f) => f.k + ' median ' + Math.round(f.median * 10) / 10 + ' ' + f.unit + ' of ' + f.budget
    if (over.length) out[id] = { status: 'over budget', name, detail: over.map(say).join('; ') }
    else out[id] = { status: 'passed', name, detail: figures.map(say).join('; ') + (t.provisional ? '; provisional, other builds ran' : '') }
  }
  return out
}

const RUNNERS = { 'blood-test': bloodTest, e2e: scriptRunner('e2e'), perf: perfRunner }

function runAll(listed, kinds, bloodDir, blood) {
  const results = {}
  const byRunner = {}
  for (const p of listed) (byRunner[kinds[p.kind]?.runner] ??= []).push(p)
  for (const [runner, parts] of Object.entries(byRunner)) {
    const run = RUNNERS[runner]
    if (!run) {
      for (const p of parts)
        results[p.test] = { status: 'no runner', detail: 'kind ' + p.kind + ' runs on ' + runner + ', which this script does not have yet (the registry says ' + kinds[p.kind]?.from + ' brings it)' }
      continue
    }
    Object.assign(
      results,
      run(
        parts.map((p) => p.test),
        bloodDir,
        blood
      )
    )
  }
  return results
}

function breaksOf(root) {
  const dir = path.join(root, 'blood/parity/breaks')
  if (!fs.existsSync(dir)) return []
  return fs
    .readdirSync(dir)
    .filter((f) => f.endsWith('.patch'))
    .sort()
    .map((f) => {
      const text = fs.readFileSync(path.join(dir, f), 'utf8')
      const head = text.split(/^diff --git /m)[0]
      const line = /^Breaks:(.*)$/m.exec(head)
      return { file: path.join(dir, f), name: 'breaks/' + f, ids: line ? line[1].trim().split(/\s+/).filter(Boolean) : [] }
    })
}

// A throwaway copy of HEAD's blood/ in a temporary folder; the checkout is never touched.
function copyOfHead(root) {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'mint-verify-'))
  execFileSync('sh', ['-c', 'git -C "$1" archive HEAD blood | tar -x -C "$2"', 'sh', root, tmp])
  const store = path.join(root, 'blood/.blood')
  if (fs.existsSync(store)) {
    const clone = spawnSync('cp', ['-c', '-R', store, path.join(tmp, 'blood/.blood')])
    if (clone.status !== 0) execFileSync('cp', ['-R', store, path.join(tmp, 'blood/.blood')])
  }
  return tmp
}

function proveBreaks(root, listed, kinds, blood) {
  const errors = []
  const all = breaksOf(root)
  const known = new Set(listed.map((p) => p.test))
  const named = new Set(all.flatMap((b) => b.ids))
  for (const b of all) if (!b.ids.length) errors.push(b.name + ' has no "Breaks:" line naming the tests it breaks')
  for (const p of listed) if (!named.has(p.test)) errors.push(tag(p.test) + ' no break: no patch under blood/parity/breaks/ names it')
  for (const b of all) {
    const mine = b.ids.filter((id) => known.has(id))
    if (!mine.length) continue
    const parts = listed.filter((p) => mine.includes(p.test))
    const tmp = copyOfHead(root)
    try {
      const apply = spawnSync('git', ['apply', b.file], { cwd: tmp, encoding: 'utf8' })
      if (apply.status !== 0) {
        errors.push(b.name + ' does not apply to HEAD: ' + first(apply.stderr))
        continue
      }
      const broken = runAll(parts, kinds, path.join(tmp, 'blood'), blood)
      for (const id of mine) {
        const r = broken[id]
        if (r.status === 'passed') errors.push(tag(id) + ' unbroken: it still passes with ' + b.name + ' applied')
        else if (r.status !== 'failed') errors.push(tag(id) + ' with ' + b.name + ' applied is ' + r.status + ', not failed, so the break proves nothing: ' + r.detail)
        else console.log('broken  ' + tag(id) + ' fails with ' + b.name + ': ' + r.detail)
      }
      const undo = spawnSync('git', ['apply', '-R', b.file], { cwd: tmp, encoding: 'utf8' })
      if (undo.status !== 0) {
        errors.push(b.name + ' does not come off again: ' + first(undo.stderr))
        continue
      }
      const again = runAll(parts, kinds, path.join(tmp, 'blood'), blood)
      for (const id of mine) if (again[id].status !== 'passed') errors.push(tag(id) + ' does not pass again without ' + b.name + ': ' + again[id].status + ' ' + again[id].detail)
    } finally {
      fs.rmSync(tmp, { recursive: true, force: true })
    }
  }
  return errors
}

export function verify(argv) {
  const args = [...argv]
  const flag = (name) => {
    const i = args.indexOf(name)
    if (i < 0) return undefined
    const v = args[i + 1]
    if (v === undefined || v.startsWith('--')) throw new Usage(name + ' needs a value')
    args.splice(i, 2)
    return v
  }
  const root = path.resolve(flag('--root') ?? path.join(HERE, '../..'))
  const save = flag('--save'),
    from = flag('--from')
  const breaks = args.includes('--breaks')
  const rest = args.filter((a) => a !== '--breaks')
  if (rest.length !== 1 || rest[0].startsWith('-')) throw new Usage('give one slice, such as S01')
  if (save && from) throw new Usage('--save and --from do not go together')
  const slice = rest[0]
  const r = JSON.parse(fs.readFileSync(path.join(root, 'blood/parity/registry.json'), 'utf8'))
  if (!r.slices?.[slice]) throw new Usage('the registry has no slice ' + slice)
  const md = path.join(root, 'blood/parity/features.md')
  if (fs.existsSync(md)) {
    const errors = check(r, inventory(fs.readFileSync(md, 'utf8')))
    if (errors.length) {
      console.log('registry: ' + errors.join('\n registry: '))
      return 1
    }
  }
  const kinds = r.kinds ?? {}
  const listed = items(r)
    .flatMap((it) => it.parts ?? [])
    .filter((p) => p.proves === slice)
  console.log('verify ' + slice + ': ' + listed.length + ' listed tests in ' + root)
  if (!listed.length) {
    console.log('FAIL the registry lists no test for ' + slice + ', so nothing proves it')
    return 1
  }

  const at = provenance(root)
  let results, ran
  if (from) {
    const saved = JSON.parse(fs.readFileSync(from, 'utf8'))
    ran = { commit: saved.commit, dirty: saved.dirty ?? '' }
    results = {}
    for (const p of listed) results[p.test] = saved.slice === slice && saved.results?.[p.test] ? saved.results[p.test] : { status: 'missing', detail: 'not in ' + from }
  } else {
    ran = at
    if (!at.dirty) {
      results = runAll(listed, kinds, path.join(root, 'blood'), bloodBin())
      const after = provenance(root)
      if (after.commit !== at.commit || after.dirty) ran = after
    } else results = {}
  }
  const why = ran.dirty
    ? 'the tree is dirty, so the results belong to no commit: ' + ran.dirty.split('\n').slice(0, 3).join(', ')
    : ran.commit !== at.commit
      ? 'the results ran on ' + ran.commit.slice(0, 12) + ', not HEAD ' + at.commit.slice(0, 12)
      : ''
  if (why) for (const p of listed) results[p.test] = { status: 'stale', name: results[p.test]?.name, detail: why }

  let bad = 0
  for (const p of listed) {
    const res = results[p.test] ?? { status: 'missing', detail: 'no result' }
    if (res.status !== 'passed') bad++
    console.log((res.status === 'passed' ? 'ok      ' : 'FAIL    ') + tag(p.test) + ' ' + p.kind + ' ' + res.status + (res.detail ? ': ' + res.detail : '') + (res.name ? '  (' + res.name + ')' : ''))
  }
  if (save && !why) fs.writeFileSync(save, JSON.stringify({ slice, commit: at.commit, dirty: '', results }, null, 1) + '\n')
  if (breaks) {
    const errors = why ? [why] : proveBreaks(root, listed, kinds, bloodBin())
    for (const e of errors) console.log('FAIL    ' + e)
    bad += errors.length
  }
  console.log(
    (bad ? 'FAIL ' : 'ok ') +
      slice +
      ': ' +
      (listed.length - Object.values(results).filter((x) => x.status !== 'passed').length) +
      ' of ' +
      listed.length +
      ' listed tests passed' +
      (breaks ? ', breaks checked' : '') +
      ' at ' +
      at.commit.slice(0, 12)
  )
  return bad ? 1 : 0
}

const isMain = process.argv[1] && fs.realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)
if (isMain) {
  const argv = process.argv.slice(2)
  let code
  try {
    if (argv.includes('-h') || argv.includes('--help')) {
      console.log(usage())
      code = 0
    } else if (argv.includes('--self-test')) code = (await import('./verify-self-test.mjs')).selfTest(bloodBin())
    else code = verify(argv)
  } catch (e) {
    if (!(e instanceof Usage)) throw e
    console.error('verify: ' + e.message)
    console.error(usage())
    code = 2
  }
  process.exit(code)
}
