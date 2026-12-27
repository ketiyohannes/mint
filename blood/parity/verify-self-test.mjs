// verify --self-test: a fixture workspace in a temporary git repository, with one slice per case,
// so every failure verify claims to catch is shown caught, and a clean slice is shown passing.
// Its failing tests live only in that temporary folder, never in this repository.
import { execFileSync, spawnSync } from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const VERIFY = fileURLToPath(new URL('./verify.mjs', import.meta.url))
const SCRIPTS = fileURLToPath(new URL('../scripts/', import.meta.url))
// The e2e and perf runners as they are in this repository, copied into the fixture so verify
// drives the real ones.
const RUNNER = ['e2e', 'perf', 'lib/e2e.mjs', 'lib/e2e-run.mjs', 'lib/e2e-cli.mjs', 'lib/testhost.mjs', 'lib/perf.mjs', 'lib/perf-run.mjs', 'lib/perf-cli.mjs']

const TESTS = `namespace fx;

test "[T-PASS.1] doubling two gives four" { assert double(2) == 4 }

test "[T-FAIL.1] doubling two gives five" { assert double(2) == 5 }

@skip("waits for a later slice")
test "[T-SKIP.1] doubling one gives two" { assert double(1) == 2 }

test "[T-EMPTY.1] doubling runs" { let _ = double(3) }

test "[T-DUP.1] doubling zero gives zero" { assert double(0) == 0 }

test "[T-DUP.1] doubling one gives two" { assert double(1) == 2 }

test "[T-BREAK.1] doubling three gives six" { assert double(3) == 6 }

test "[T-UNBROKEN.1] halving four gives two" { assert half(4) == 2 }

test "[T-NOBREAK.1] halving two gives one" { assert half(2) == 1 }
`

const SOURCE = '// Small arithmetic for the verify fixture.\nnamespace fx;\n\npub fn double(x: u64) -> u64 { x * 2 }\n\npub fn half(x: u64) -> u64 { x / 2 }\n'

// End-to-end tests need no test host to show how verify reads the runner's results.
const SCENARIOS = `import { test, NoGpu } from '../../scripts/lib/e2e.mjs'
import { double } from './fx.mjs'

test('[T-E2EPASS.1] doubling two gives four, end to end', (t) => t.equal(double(2), 4))

test('[T-E2EFAIL.1] doubling two gives five, end to end', (t) => t.equal(double(2), 5))

test('[T-E2ESKIP.1] doubling one gives two, end to end', (t) => t.equal(double(1), 2), { skip: 'waits for a later slice' })

test('[T-E2EEMPTY.1] doubling runs, end to end', () => {
  double(3)
})

test('[T-E2EDUP.1] doubling zero gives zero, end to end', (t) => t.equal(double(0), 0))

test('[T-E2EDUP.1] doubling one gives two, end to end', (t) => t.equal(double(1), 2))

test('[T-E2EBREAK.1] doubling three gives six, end to end', (t) => t.equal(double(3), 6))

test('[T-E2EGPU.1] drawing needs a Metal device', () => {
  throw new NoGpu('no Metal device: the test host cannot draw a window')
})
`

const E2E_SOURCE = '// Small arithmetic for the end-to-end fixture.\nexport const double = (x) => x * 2\n'

// Performance scenarios need no test host either: each run returns its figures, one file each.
const perfScenario = (id, title, figures, budget = { ms: 20 }) =>
  "import { scenario } from '../../scripts/lib/perf.mjs'\n\n" +
  'scenario({\n' +
  '  title: ' +
  JSON.stringify('[' + id + '.1] ' + title) +
  ',\n' +
  "  units: { ms: 'ms', mib: 'MiB' },\n" +
  '  budget: ' +
  JSON.stringify(budget) +
  ',\n' +
  '  run: () => (' +
  figures +
  ')\n' +
  '})\n'

const PERF = {
  'fx-pass': perfScenario('T-PERFPASS', 'doubling takes 10 ms of its 20', '{ ms: 10, mib: 4 }'),
  'fx-over': perfScenario('T-PERFOVER', 'doubling takes 30 ms of its 20', '{ ms: 30, mib: 4 }'),
  'fx-none': perfScenario('T-PERFNONE', 'doubling reports no time', '{ mib: 4 }'),
  'fx-unbudgeted': perfScenario('T-PERFNOBUDGET', 'doubling has no budget', '{ ms: 10, mib: 4 }', {})
}

const CASES = [
  // [slice, kind, test id, how verify must fail (null: it must pass)]
  ['SPASS', 'unit', 'T-PASS', null],
  ['SMISSING', 'unit', 'T-MISSING', 'missing'],
  ['SSKIP', 'unit', 'T-SKIP', 'skipped'],
  ['SEMPTY', 'unit', 'T-EMPTY', 'empty'],
  ['SFAIL', 'unit', 'T-FAIL', 'failed'],
  ['SDUP', 'unit', 'T-DUP', 'duplicate'],
  ['SRUNNER', 'picture', 'T-PICTURE', 'no runner'],
  ['SBREAK', 'unit', 'T-BREAK', null],
  ['SUNBROKEN', 'unit', 'T-UNBROKEN', 'unbroken'],
  ['SNOBREAK', 'unit', 'T-NOBREAK', 'no break'],
  ['SREFUSE', 'unit', 'T-REFUSE', 'refused'],
  ['SE2EPASS', 'e2e', 'T-E2EPASS', null],
  ['SE2EMISSING', 'e2e', 'T-E2EMISSING', 'missing'],
  ['SE2ESKIP', 'e2e', 'T-E2ESKIP', 'skipped'],
  ['SE2EEMPTY', 'e2e', 'T-E2EEMPTY', 'empty'],
  ['SE2EFAIL', 'e2e', 'T-E2EFAIL', 'failed'],
  ['SE2EDUP', 'e2e', 'T-E2EDUP', 'duplicate'],
  ['SE2EGPU', 'e2e', 'T-E2EGPU', 'refused'],
  ['SE2EBREAK', 'e2e', 'T-E2EBREAK', null],
  ['SE2EREFUSE', 'e2e', 'T-E2EREFUSE', 'refused'],
  ['SPERFPASS', 'perf', 'T-PERFPASS', null],
  ['SPERFMISSING', 'perf', 'T-PERFMISSING', 'missing'],
  ['SPERFOVER', 'perf', 'T-PERFOVER', 'over budget'],
  ['SPERFNONE', 'perf', 'T-PERFNONE', 'no samples'],
  ['SPERFNOBUDGET', 'perf', 'T-PERFNOBUDGET', 'no budget']
]

// Cases that need a later commit of the fixture, run after the rest.
const LATER = ['SREFUSE', 'SE2EREFUSE']

function registry() {
  const slices = { S00: { needs: [], packages: [] } }
  for (const [s] of CASES) slices[s] = { needs: ['S00'], packages: [] }
  return {
    kinds: { unit: { runner: 'blood-test', from: 'S00' }, e2e: { runner: 'e2e', from: 'S00' }, perf: { runner: 'perf', from: 'S00' }, picture: { runner: 'picture', from: 'S03' } },
    slices,
    features: CASES.map(([s, kind, id]) => ({ id, name: id, slice: s, parts: [{ test: id + '.1', kind, proves: s, does: 'The fixture case ' + id + '.' }] }))
  }
}

function write(dir, files) {
  for (const [f, text] of Object.entries(files)) {
    fs.mkdirSync(path.dirname(path.join(dir, f)), { recursive: true })
    fs.writeFileSync(path.join(dir, f), text)
  }
}

export function selfTest(blood) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'mint-verify-fixture-'))
  const sh = (...args) => execFileSync(args[0], args.slice(1), { cwd: dir, encoding: 'utf8' })
  const commit = (msg) => {
    sh('git', 'add', '-A')
    sh('git', 'commit', '-q', '--no-verify', '-m', msg)
  }
  let bad = 0
  try {
    write(dir, {
      '.gitignore': '.blood/\nout/\nreceipt.json\nreceipt-e2e.json\n',
      'blood/workspace.blood': 'Workspace { members: ["pkg"], toolchain: "0.0.22" }\n',
      'blood/pkg/package.blood': 'Package { name: "fx" }\n',
      'blood/pkg/fx.blood': SOURCE,
      'blood/pkg/fx_tests.blood': TESTS,
      'blood/parity/registry.json': JSON.stringify(registry(), null, 1) + '\n',
      'blood/app/e2e/fx.mjs': E2E_SOURCE,
      'blood/app/e2e/fx.e2e.mjs': SCENARIOS,
      ...Object.fromEntries(Object.entries(PERF).map(([name, text]) => ['blood/app/perf/' + name + '.perf.mjs', text]))
    })
    for (const f of RUNNER) {
      fs.mkdirSync(path.dirname(path.join(dir, 'blood/scripts', f)), { recursive: true })
      fs.copyFileSync(path.join(SCRIPTS, f), path.join(dir, 'blood/scripts', f))
    }
    sh('git', 'init', '-q')
    // The breaks are made the way the real ones are: edit, git diff, undo.
    const breakWith = (name, ids, from, to, file = 'blood/pkg/fx.blood', source = SOURCE) => {
      sh('git', 'add', '-A')
      fs.writeFileSync(path.join(dir, file), source.replace(from, to))
      const diff = sh('git', 'diff', '--', file)
      fs.writeFileSync(path.join(dir, file), source)
      write(dir, { ['blood/parity/breaks/' + name + '.patch']: 'Breaks: ' + ids + '\n\n' + diff })
    }
    breakWith('double', 'T-BREAK.1', 'x * 2', 'x * 3')
    breakWith('comment', 'T-UNBROKEN.1', 'Small arithmetic', 'Tiny arithmetic')
    breakWith('e2e-double', 'T-E2EBREAK.1', 'x * 2', 'x * 3', 'blood/app/e2e/fx.mjs', E2E_SOURCE)
    commit('fixture')

    const run = (...args) => {
      const r = spawnSync(process.execPath, [VERIFY, ...args, '--root', dir], { encoding: 'utf8', env: { ...process.env, BLOOD: blood } })
      return { code: r.status, out: (r.stdout + r.stderr).trim() }
    }
    const expect = (name, r, want, id) => {
      const line = r.out.split('\n').find((l) => l.startsWith('FAIL') && l.includes(id) && l.includes(want))
      const ok = want === null ? r.code === 0 : r.code === 1 && !!line
      if (!ok) bad++
      console.log((ok ? 'caught ' : 'MISSED ') + name + ': ' + (want === null ? 'exit ' + r.code + (r.code ? '\n' + r.out : '') : (line ?? 'exit ' + r.code + '\n' + r.out)))
    }
    for (const [slice, , id, want] of CASES) {
      if (LATER.includes(slice)) continue
      const breaks = ['SBREAK', 'SUNBROKEN', 'SNOBREAK', 'SE2EBREAK'].includes(slice)
      const name = want === null ? (breaks ? 'a test that its break breaks passes --breaks' : 'a clean, passing test passes') : want
      expect(name, run(slice, ...(breaks ? ['--breaks'] : [])), want, id + '.1')
    }

    // The e2e runner itself exits 10 when the only trouble is a missing Metal device.
    const gpu = spawnSync(path.join(dir, 'blood/scripts/e2e'), ['-k', '[T-E2EGPU.1]'], { cwd: path.join(dir, 'blood'), encoding: 'utf8' })
    const gpuOk = gpu.status === 10
    if (!gpuOk) bad++
    console.log((gpuOk ? 'caught ' : 'MISSED ') + 'no Metal device: scripts/e2e exits ' + gpu.status + (gpuOk ? '' : '\n' + gpu.stdout + gpu.stderr))

    const receipt = path.join(dir, 'receipt.json')
    const e2eReceipt = path.join(dir, 'receipt-e2e.json')
    expect('saved results pass on their own commit', run('SPASS', '--save', receipt), null, 'T-PASS.1')
    expect('saved results pass when read back on the same commit', run('SPASS', '--from', receipt), null, 'T-PASS.1')
    expect('saved e2e results pass on their own commit', run('SE2EPASS', '--save', e2eReceipt), null, 'T-E2EPASS.1')
    expect('saved e2e results pass when read back on the same commit', run('SE2EPASS', '--from', e2eReceipt), null, 'T-E2EPASS.1')
    write(dir, { 'blood/pkg/fx.blood': SOURCE + '\npub fn triple(x: u64) -> u64 { x * 3 }\n' })
    commit('a later commit')
    expect('stale commit', run('SPASS', '--from', receipt), 'stale', 'T-PASS.1')
    expect('stale commit, e2e', run('SE2EPASS', '--from', e2eReceipt), 'stale', 'T-E2EPASS.1')

    fs.appendFileSync(path.join(dir, 'blood/pkg/fx.blood'), '\npub fn quadruple(x: u64) -> u64 { x * 4 }\n')
    expect('dirty tree', run('SPASS'), 'stale', 'T-PASS.1')
    expect('dirty tree, e2e', run('SE2EPASS'), 'stale', 'T-E2EPASS.1')
    sh('git', 'checkout', '-q', '--', '.')

    // A scenario file that does not load refuses the tests it would have held.
    write(dir, { 'blood/app/e2e/broken.e2e.mjs': "import { test } from '../../scripts/lib/e2e.mjs'\ntest('[T-E2EREFUSE.1] never loads', (t) => t.ok(true)\n" })
    commit('a scenario that does not load')
    expect('refused, e2e', run('SE2EREFUSE'), 'refused', 'T-E2EREFUSE.1')

    // Last, because a refused test makes blood refuse the whole workspace for lint as well.
    fs.appendFileSync(path.join(dir, 'blood/pkg/fx_tests.blood'), '\ntest "[T-REFUSE.1] taped without a seed" (mut t: std.Tape) { let x = t.draw<u64>(); assert double(x) == x + x }\n')
    commit('a refused test')
    expect('refused', run('SREFUSE'), 'refused', 'T-REFUSE.1')
  } finally {
    fs.rmSync(dir, { recursive: true, force: true })
  }
  console.log(bad ? 'FAIL verify missed ' + bad + ' case(s)' : 'ok verify caught every case')
  return bad ? 1 : 0
}
