// The parity map in registry.json: loading, its one written form, and the rules it must keep.
// check-registry.mjs, check-packages.mjs and verify.mjs all read the map through here.
import fs from 'node:fs'

export const REGISTRY = new URL('./registry.json', import.meta.url)
const FEATURES_MD = new URL('./features.md', import.meta.url)

export const load = (file = REGISTRY) => JSON.parse(fs.readFileSync(file, 'utf8'))

// features.md is the inventory the map must cover, item for item.
export function inventory(text = fs.readFileSync(FEATURES_MD, 'utf8')) {
  const ids = (re) => [...text.matchAll(re)].map((m) => m[1])
  const listed = (label) => {
    const line = text.split('\n').find((l) => l.startsWith('- **' + label))
    return line ? [...line.matchAll(/F-\d+/g)].map((m) => m[0]) : []
  }
  return {
    features: ids(/^\| (F-\d+) /gm),
    steps: ids(/^\| (S-\d+) /gm),
    // KT accepted every numbered proposal except 5, 8 and 13.
    additions: [1, 2, 3, 4, 6, 7, 9, 10, 11, 12, 14, 15, 16].map((n) => 'A-' + String(n).padStart(2, '0')),
    // Nothing drives these today, so each needs a test that clicks through the real interface.
    untested: listed('No test at all:'),
    undriven: listed('Logic is unit-tested, the UI is not driven:')
  }
}

export const items = (r) => [...(r.features ?? []), ...(r.additions ?? []), ...(r.steps ?? [])]

// Every slice each slice waits for, directly or through others.
export function before(r) {
  const out = {}
  const walk = (s, seen) => {
    for (const n of r.slices[s]?.needs ?? []) if (!seen.has(n)) (seen.add(n), walk(n, seen))
    return seen
  }
  for (const s of Object.keys(r.slices)) out[s] = walk(s, new Set())
  return out
}

// One item or package per line, so a change to one shows as a one-line diff.
const ORDER = {
  item: ['id', 'name', 'slice', 'needs', 'parts'],
  part: ['test', 'kind', 'proves', 'does'],
  package: ['name', 'uses', 'testUses', 'testOnly'],
  kind: ['runner', 'from'],
  slice: ['needs', 'packages']
}
const TOP = ['kinds', 'earlyBodies', 'rootOwners', 'slices', 'packages', 'waves', 'additions', 'features', 'steps']

function inline(v, order) {
  if (Array.isArray(v)) return '[' + v.map((x) => inline(x, ORDER.part)).join(', ') + ']'
  if (v && typeof v === 'object') {
    const keys = [...(order ?? []).filter((k) => k in v), ...Object.keys(v).filter((k) => !(order ?? []).includes(k))]
    return '{' + keys.map((k) => JSON.stringify(k) + ': ' + inline(v[k], ORDER.part)).join(', ') + '}'
  }
  return JSON.stringify(v)
}

export function format(r) {
  const block = (key, v) => {
    const order = { kinds: ORDER.kind, slices: ORDER.slice, packages: ORDER.package }[key] ?? ORDER.item
    const rows = Array.isArray(v) ? v.map((x) => inline(x, order)) : Object.entries(v).map(([k, x]) => JSON.stringify(k) + ': ' + inline(x, order))
    const [open, close] = Array.isArray(v) ? ['[', ']'] : ['{', '}']
    return JSON.stringify(key) + ': ' + open + (rows.length ? '\n    ' + rows.join(',\n    ') + '\n  ' : '') + close
  }
  const keys = [...TOP.filter((k) => k in r), ...Object.keys(r).filter((k) => !TOP.includes(k))]
  return '{\n  ' + keys.map((k) => block(k, r[k])).join(',\n  ') + '\n}\n'
}

export function check(r, inv = inventory(), text) {
  const errors = []
  const same = (name, want, got) => {
    const g = new Set(got)
    if (g.size !== got.length) errors.push('duplicate ' + name)
    for (const x of want) if (!g.has(x)) errors.push('missing ' + name + ' ' + x)
    for (const x of g) if (!want.includes(x)) errors.push('unknown ' + name + ' ' + x)
  }
  const closure = (start, next) => {
    const seen = new Set()
    const walk = (s, path) => {
      for (const n of next(s) ?? []) {
        if (n === start || path.includes(n)) {
          errors.push('cycle at ' + n)
          continue
        }
        if (!seen.has(n)) (seen.add(n), walk(n, [...path, n]))
      }
    }
    walk(start, [start])
    return seen
  }
  const slices = Object.keys(r.slices)
  same(
    'feature',
    inv.features,
    r.features.map((f) => f.id)
  )
  same(
    'addition',
    inv.additions,
    r.additions.map((a) => a.id)
  )
  for (const a of r.additions) if (!r.slices[a.slice]) errors.push(a.id + ' has no slice')
  same(
    'step',
    inv.steps,
    r.steps.map((s) => s.id)
  )
  same('slice in the order', slices, r.waves.flat())
  for (const s of slices) for (const n of r.slices[s].needs) if (!r.slices[n]) errors.push(s + ' needs unknown ' + n)
  const prior = Object.fromEntries(slices.map((s) => [s, closure(s, (x) => r.slices[x]?.needs)]))
  const owner = Object.fromEntries(r.features.map((f) => [f.id, f.slice]))
  for (const f of r.features) if (!r.slices[f.slice]) errors.push(f.id + ' has no slice')
  for (const s of r.steps) {
    if (!r.slices[s.slice]) {
      errors.push(s.id + ' has no slice')
      continue
    }
    if (!s.needs.length) errors.push(s.id + ' lists no features')
    for (const f of s.needs) if (owner[f] !== s.slice && !prior[s.slice].has(owner[f])) errors.push(s.id + ' in ' + s.slice + ' needs ' + f + ' from ' + owner[f])
  }
  const done = new Set()
  for (const w of r.waves) {
    if (w.length > 3) errors.push('more than three builds: ' + w)
    for (const s of w) for (const n of r.slices[s]?.needs ?? []) if (!done.has(n)) errors.push(s + ' starts before ' + n)
    w.forEach((s) => done.add(s))
  }

  // Packages: who owns each, what each may use, and test-only code kept out of the app.
  const packages = Object.keys(r.packages),
    by = {}
  const uses = (p) => r.packages[p]?.uses
  same(
    'package owner',
    packages.filter((p) => !r.rootOwners[p]),
    slices.flatMap((s) => r.slices[s].packages)
  )
  for (const s of slices) for (const p of r.slices[s].packages) by[p] = s
  const early = new Set()
  for (const p of packages) {
    closure(p, uses)
    for (const u of uses(p) ?? []) {
      if (!r.packages[u]) {
        errors.push(p + ' uses unknown ' + u)
        continue
      }
      if (r.packages[u].testOnly && !r.packages[p].testOnly) errors.push(p + ' ships, so it may not use test-only ' + u)
      if (r.rootOwners[p] || r.rootOwners[u] || by[p] === by[u] || prior[by[p]]?.has(by[u])) continue
      if (r.earlyBodies.includes(p + ' > ' + u)) early.add(p + ' > ' + u)
      else errors.push(p + ' (' + by[p] + ') uses ' + u + ' (' + by[u] + ') too early')
    }
    for (const u of r.packages[p].testUses ?? []) if (!r.packages[u]?.testOnly) errors.push(p + ' lists ' + u + ' in testUses, which is not a test-only package')
  }
  same('early body', r.earlyBodies, [...early])
  for (const p of Object.keys(r.rootOwners)) for (const u of closure(p, uses)) if (r.packages[u]?.testOnly) errors.push('the app ' + p + ' depends on test-only package ' + u)

  // Parts: every item splits into behaviours, each with one test, a runner and the slice that proves it.
  const kinds = r.kinds ?? {}
  for (const [k, v] of Object.entries(kinds)) if (!r.slices[v.from] || !v.runner) errors.push('kind ' + k + ' needs a runner and the slice that brings it')
  const atOrAfter = (late, early) => late === early || prior[late]?.has(early)
  const tests = new Set()
  for (const it of items(r)) {
    if (!Array.isArray(it.parts) || !it.parts.length) {
      errors.push(it.id + ' has no parts')
      continue
    }
    for (const p of it.parts) {
      const at = it.id + ' part ' + p.test
      if (!new RegExp('^' + it.id + '\\.\\d+$').test(p.test ?? '')) errors.push(it.id + ' has a part whose test id ' + p.test + ' is not ' + it.id + '.<n>')
      if (tests.has(p.test)) errors.push('test id ' + p.test + ' is listed twice')
      tests.add(p.test)
      if (typeof p.does !== 'string' || !p.does.trim()) errors.push(at + ' does not say what it does')
      if (!kinds[p.kind]) errors.push(at + ' has unknown kind ' + p.kind)
      if (!r.slices[p.proves]) errors.push(at + ' is proved by unknown slice ' + p.proves)
      else {
        if (r.slices[it.slice] && !atOrAfter(p.proves, it.slice)) errors.push(at + ' is proved in ' + p.proves + ', before ' + it.slice + ' builds ' + it.id)
        if (kinds[p.kind] && !atOrAfter(p.proves, kinds[p.kind].from)) errors.push(at + ' is proved in ' + p.proves + ', before ' + kinds[p.kind].from + ' brings the ' + p.kind + ' runner')
      }
      for (const k of Object.keys(p)) if (!ORDER.part.includes(k)) errors.push(at + ' has unknown field ' + k)
    }
  }
  const byId = Object.fromEntries(items(r).map((it) => [it.id, it]))
  for (const f of new Set([...inv.untested, ...inv.undriven]))
    if (!(byId[f]?.parts ?? []).some((p) => p.kind === 'interface' || p.kind === 'e2e')) errors.push(f + ' has no test today, so it needs an interface or e2e part')
  if (text !== undefined && text !== format(r)) errors.push('registry.json is not in its written form; run node blood/parity/check-registry.mjs --write')
  return errors
}
