// verify --self-test: a fixture workspace in a temporary git repository, with one slice per case,
// so every failure verify claims to catch is shown caught, and a clean slice is shown passing.
// Its failing tests live only in that temporary folder, never in this repository.
import { execFileSync, spawnSync } from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const VERIFY = fileURLToPath(new URL('./verify.mjs', import.meta.url))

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

const CASES = [
  // [slice, kind, test id, how verify must fail (null: it must pass)]
  ['SPASS', 'unit', 'T-PASS', null],
  ['SMISSING', 'unit', 'T-MISSING', 'missing'],
  ['SSKIP', 'unit', 'T-SKIP', 'skipped'],
  ['SEMPTY', 'unit', 'T-EMPTY', 'empty'],
  ['SFAIL', 'unit', 'T-FAIL', 'failed'],
  ['SDUP', 'unit', 'T-DUP', 'duplicate'],
  ['SRUNNER', 'e2e', 'T-E2E', 'no runner'],
  ['SBREAK', 'unit', 'T-BREAK', null],
  ['SUNBROKEN', 'unit', 'T-UNBROKEN', 'unbroken'],
  ['SNOBREAK', 'unit', 'T-NOBREAK', 'no break'],
  ['SREFUSE', 'unit', 'T-REFUSE', 'refused']
]

function registry() {
  const slices = { S00: { needs: [], packages: [] } }
  for (const [s] of CASES) slices[s] = { needs: ['S00'], packages: [] }
  return {
    kinds: { unit: { runner: 'blood-test', from: 'S00' }, e2e: { runner: 'e2e', from: 'S00' } },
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
      '.gitignore': '.blood/\nreceipt.json\n',
      'blood/workspace.blood': 'Workspace { members: ["pkg"], toolchain: "0.0.22" }\n',
      'blood/pkg/package.blood': 'Package { name: "fx" }\n',
      'blood/pkg/fx.blood': SOURCE,
      'blood/pkg/fx_tests.blood': TESTS,
      'blood/parity/registry.json': JSON.stringify(registry(), null, 1) + '\n'
    })
    sh('git', 'init', '-q')
    // The breaks are made the way the real ones are: edit, git diff, undo.
    const breakWith = (name, ids, from, to) => {
      sh('git', 'add', '-A')
      fs.writeFileSync(path.join(dir, 'blood/pkg/fx.blood'), SOURCE.replace(from, to))
      const diff = sh('git', 'diff', '--', 'blood/pkg/fx.blood')
      fs.writeFileSync(path.join(dir, 'blood/pkg/fx.blood'), SOURCE)
      write(dir, { ['blood/parity/breaks/' + name + '.patch']: 'Breaks: ' + ids + '\n\n' + diff })
    }
    breakWith('double', 'T-BREAK.1', 'x * 2', 'x * 3')
    breakWith('comment', 'T-UNBROKEN.1', 'Small arithmetic', 'Tiny arithmetic')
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
      if (slice === 'SREFUSE') continue
      const breaks = ['SBREAK', 'SUNBROKEN', 'SNOBREAK'].includes(slice)
      const name = want === null ? (breaks ? 'a test that its break breaks passes --breaks' : 'a clean, passing test passes') : want
      expect(name, run(slice, ...(breaks ? ['--breaks'] : [])), want, id + '.1')
    }

    const receipt = path.join(dir, 'receipt.json')
    expect('saved results pass on their own commit', run('SPASS', '--save', receipt), null, 'T-PASS.1')
    expect('saved results pass when read back on the same commit', run('SPASS', '--from', receipt), null, 'T-PASS.1')
    write(dir, { 'blood/pkg/fx.blood': SOURCE + '\npub fn triple(x: u64) -> u64 { x * 3 }\n' })
    commit('a later commit')
    expect('stale commit', run('SPASS', '--from', receipt), 'stale', 'T-PASS.1')

    fs.appendFileSync(path.join(dir, 'blood/pkg/fx.blood'), '\npub fn quadruple(x: u64) -> u64 { x * 4 }\n')
    expect('dirty tree', run('SPASS'), 'stale', 'T-PASS.1')
    sh('git', 'checkout', '-q', '--', '.')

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
