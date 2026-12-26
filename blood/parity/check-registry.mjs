// Proves the parity map is consistent. Run: node blood/parity/check-registry.mjs [--self-test] [--write]
import fs from 'node:fs'
import { REGISTRY, check, format, inventory, load } from './registry.mjs'

const inv = inventory()
if (process.argv.includes('--write')) fs.writeFileSync(REGISTRY, format(load()))
const text = fs.readFileSync(REGISTRY, 'utf8')
const r = JSON.parse(text),
  errors = check(r, inv, text)
const parts = r.features.concat(r.additions, r.steps).flatMap((x) => x.parts ?? [])
const count = (key) => parts.reduce((n, p) => ((n[p[key]] = (n[p[key]] ?? 0) + 1), n), {})
console.log(
  JSON.stringify(
    {
      features: r.features.length,
      additions: r.additions.length,
      steps: r.steps.length,
      edges: r.steps.reduce((n, s) => n + s.needs.length, 0),
      parts: parts.length,
      byKind: count('kind'),
      bySlice: Object.fromEntries(Object.entries(count('proves')).sort()),
      earlyBodies: r.earlyBodies,
      errors
    },
    null,
    1
  )
)
let bad = errors.length
if (process.argv.includes('--self-test')) {
  const part = (x, test) =>
    x.features
      .concat(x.additions, x.steps)
      .flatMap((i) => i.parts)
      .find((p) => p.test === test)
  const breaks = {
    'duplicate step': (x) => x.steps.push(x.steps[0]),
    'missing feature': (x) => x.features.pop(),
    'missing addition': (x) => x.additions.pop(),
    'feature without a slice': (x) => delete x.features[0].slice,
    'slice listed twice': (x) => x.waves.at(-1).push('S01'),
    'four builds at once': (x) => {
      x.waves[3] = x.waves[3].filter((s) => s !== 'S03')
      x.waves[2].push('S03')
    },
    'package without an owner': (x) => x.slices.S09.packages.pop(),
    'package used too early': (x) => x.packages.shell.uses.push('migrate'),
    'slice cycle': (x) => x.slices.S01.needs.push('S20'),
    'package cycle': (x) => x.packages.model.uses.push('chat'),
    'step before its feature': (x) => (x.steps.find((s) => s.id === 'S-07').slice = 'S11'),
    'dropped slice edge': (x) => (x.slices.S11.needs = ['S05', 'S10']),
    'item without parts': (x) => (x.features[0].parts = []),
    'part proved before its feature is built': (x) => (part(x, 'F-001.1').proves = 'S09'),
    'part proved before its runner exists': (x) => (part(x, 'F-027.1').kind = 'e2e'),
    'part proved by an unknown slice': (x) => (part(x, 'F-001.1').proves = 'S99'),
    'part of an unknown kind': (x) => (part(x, 'F-001.1').kind = 'manual'),
    'test id listed twice': (x) => (part(x, 'F-001.2').test = 'F-001.1'),
    'test id of another item': (x) => (part(x, 'F-001.1').test = 'F-002.9'),
    'untested feature with no interface or e2e part': (x) => (x.features.find((f) => f.id === 'F-080').parts = [{ test: 'F-080.1', kind: 'unit', proves: 'S09', does: 'Renames the class.' }]),
    'test-only package in the app': (x) => x.packages.app.uses.push('fixtures'),
    'shipping package using a test-only one': (x) => x.packages.kit.uses.push('fixtures'),
    'testUses naming a shipping package': (x) => x.packages.app.testUses.push('model'),
    'registry not in its written form': { text: (t) => t.replace('},\n    {', '}, {') }
  }
  for (const [name, change] of Object.entries(breaks)) {
    const copy = JSON.parse(text)
    const changed = change.text?.(text)
    if (!change.text) change(copy)
    const found = changed ? check(JSON.parse(changed), inv, changed) : check(copy, inv)
    if (!found.length) bad++
    console.log((found.length ? 'caught ' : 'MISSED ') + name + (found.length ? ': ' + found[0] : ''))
  }
}
process.exit(bad ? 1 : 0)
