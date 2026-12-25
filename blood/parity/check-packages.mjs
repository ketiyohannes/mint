// Proves every package.blood under blood/ uses only the workspace packages its registry row allows.
// Run: node blood/parity/check-packages.mjs [--self-test]
import fs from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import { load } from './registry.mjs'

const BLOOD = path.dirname(path.dirname(fileURLToPath(import.meta.url)))
// Fetched packages, build output and npm installs are not ours.
const SKIP = new Set(['.blood', 'out', 'node_modules'])

function manifests(dir = BLOOD) {
  const found = []
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    if (SKIP.has(e.name)) continue
    const p = path.join(dir, e.name)
    if (e.isDirectory()) found.push(...manifests(p))
    else if (e.name === 'package.blood') found.push(p)
  }
  return found.sort()
}

// The entries of one list in a manifest, e.g. deps: [Dep { name: "x" } ...], however it is wrapped.
function list(text, key) {
  const m = new RegExp('(^|[^\\w])' + key + ':\\s*\\[').exec(text)
  if (!m) return []
  let depth = 0,
    end = m.index + m[0].length - 1
  for (; end < text.length; end++) {
    if (text[end] === '[') depth++
    if (text[end] === ']' && --depth === 0) break
  }
  return [...text.slice(m.index, end).matchAll(/Dep\s*\{([^}]*)\}/g)].map((d) => ({ name: /name:\s*"([^"]+)"/.exec(d[1])?.[1], source: /source:/.test(d[1]) }))
}

export function parse(text) {
  return { name: /name:\s*"([^"]+)"/.exec(text)?.[1], deps: list(text, 'deps'), testDeps: list(text, 'test_deps') }
}

export function check(r, found) {
  const errors = []
  const key = Object.fromEntries(Object.entries(r.packages).map(([k, v]) => [v.name ?? k, k]))
  for (const { file, text } of found) {
    const m = parse(text)
    const row = key[m.name]
    if (!row) {
      errors.push(file + ': package ' + m.name + ' has no row in registry.json')
      continue
    }
    const allow = (field, deps, what) => {
      for (const d of deps) {
        // A dep with a source comes from outside the workspace, such as Blood's own ui.
        if (d.source) continue
        const k = key[d.name]
        if (!k) errors.push(file + ': ' + m.name + ' ' + what + ' ' + d.name + ', which has no row in registry.json')
        else if (field === 'uses' && r.packages[k].testOnly && !r.packages[row].testOnly) errors.push(file + ': ' + m.name + ' ships, so it may not depend on test-only package ' + d.name)
        else if (!(r.packages[row][field] ?? []).includes(k)) errors.push(file + ': ' + m.name + ' ' + what + ' ' + d.name + ', which its row does not list in ' + field)
      }
    }
    allow('uses', m.deps, 'depends on')
    allow('testUses', m.testDeps, 'tests with')
  }
  return errors
}

const isMain = process.argv[1] && fs.realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)
if (isMain) {
  const r = load()
  const found = manifests().map((f) => ({ file: path.relative(path.dirname(BLOOD), f), text: fs.readFileSync(f, 'utf8') }))
  const errors = check(r, found)
  console.log(JSON.stringify({ manifests: found.map((f) => f.file), errors }, null, 1))
  let bad = errors.length || !found.length
  if (process.argv.includes('--self-test')) {
    // Planted on manifests made from the rows themselves, so other slices editing the real ones cannot break the test.
    const dep = (n) => 'Dep { name: "' + n + '" }'
    const made = Object.entries(r.packages).map(([k, v]) => ({
      file: k + '/package.blood',
      text:
        'Package {\n    name: "' +
        (v.name ?? k) +
        '"\n    deps: [\n        Dep { name: "ui", source: .Blood }\n' +
        (v.uses ?? []).map((u) => '        ' + dep(r.packages[u].name ?? u) + '\n').join('') +
        '    ]\n' +
        (v.testUses?.length ? '    test_deps: [' + v.testUses.map(dep).join(' ') + ']\n' : '') +
        '}\n'
    }))
    const clean = check(r, made)
    if (clean.length) bad = true
    console.log((clean.length ? 'MISSED ' : 'ok ') + 'manifests made from the rows pass' + (clean.length ? ': ' + clean[0] : ''))
    const edit = (file, change) => made.map((f) => (f.file === file ? { ...f, text: change(f.text) } : f))
    const breaks = {
      'a dependency its row does not allow': () => edit('chat/package.blood', (t) => t.replace(dep('model'), dep('model') + '\n        ' + dep('lessons'))),
      'a test-only package in the app': () => edit('app/package.blood', (t) => t.replace(dep('model'), dep('model') + '\n        ' + dep('probe'))),
      'a test dependency its row does not allow': () => edit('shell/package.blood', (t) => t.replace(/\n\}\n$/, '\n    test_deps: [' + dep('fixtures') + ']\n}\n')),
      'a package with no row': () => edit('welcome/package.blood', (t) => t.replace('name: "welcome"', 'name: "greeter"')),
      'a dependency with no row': () => edit('lessons/package.blood', (t) => t.replace(dep('model'), dep('model') + ' ' + dep('notes2')))
    }
    for (const [name, change] of Object.entries(breaks)) {
      const changed = change()
      const same = changed.every((f, i) => f.text === made[i].text)
      const caught = same ? [] : check(r, changed)
      if (!caught.length) bad = true
      console.log((caught.length ? 'caught ' : 'MISSED ') + name + (caught.length ? ': ' + caught[0] : same ? ' (the planted change did not apply)' : ''))
    }
  }
  process.exit(bad ? 1 : 0)
}
