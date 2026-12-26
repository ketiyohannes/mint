// Proves every package.blood under blood/ uses only the workspace packages its registry row allows,
// and every source file names only workspace packages its manifest declares: Blood itself lets a
// package use any workspace package, declared or not.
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

// The .blood files of the package whose manifest is `file`, other than the manifest.
function sourcesOf(file) {
  const found = []
  const walk = (dir) => {
    for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
      if (SKIP.has(e.name)) continue
      const p = path.join(dir, e.name)
      if (e.isDirectory()) {
        if (!fs.existsSync(path.join(p, 'package.blood'))) walk(p)
      } else if (e.name.endsWith('.blood') && e.name !== 'package.blood') found.push(p)
    }
  }
  walk(path.dirname(file))
  return found.sort()
}

// The code of a source file with comments and string text blanked, so a name in prose or in a
// message never counts as a use. What a string interpolates (`${...}`) is code and is kept.
export function code(text) {
  let out = ''
  let i = 0
  let inString = false
  const open = [] // per interpolation, how many of its own braces are open
  while (i < text.length) {
    if (inString) {
      if (text[i] === '\\' || text.startsWith('$$', i)) i += 2
      else if (text.startsWith('${', i)) (open.push(0), (inString = false), (out += ' '), (i += 2))
      else if (text[i] === '"') ((inString = false), (out += '"'), i++)
      else i++
      continue
    }
    if (text.startsWith('//', i)) {
      const end = text.indexOf('\n', i)
      i = end < 0 ? text.length : end
      continue
    }
    const char = /^'(\\.|[^\\'])'/.exec(text.slice(i, i + 4))
    if (char) {
      out += "' '"
      i += char[0].length
      continue
    }
    if (text[i] === '"') {
      inString = true
      out += '"'
      i++
      continue
    }
    if (open.length && text[i] === '{') open[open.length - 1]++
    if (open.length && text[i] === '}' && open[open.length - 1]-- === 0) {
      open.pop()
      inString = true
      out += ' '
      i++
      continue
    }
    out += text[i++]
  }
  return out
}

// Names a file binds itself (let, for, closure and fn parameters, a one-name pattern), which may
// shadow a package's name: `let host = ...` then `host.join()` is not the host package.
function bound(c) {
  const out = new Set()
  const add = (re) => {
    for (const m of c.matchAll(re)) out.add(m[1])
  }
  add(/\blet\s+(?:mut\s+)?([a-z_]\w*)\b(?!\s*\.)/g)
  add(/\bfor\s+([a-z_]\w*)\s+in\b/g)
  add(/\{\s*(?:move\s+|mut\s+)?([a-z_]\w*)\s*(?:,[^={}]*)?=>/g)
  add(/\|\s*(?:move\s+|mut\s+)?([a-z_]\w*)\s*[:|,]/g)
  add(/\.[A-Z]\w*\s*\(\s*(?:move\s+)?([a-z_]\w*)\s*\)/g)
  // A field a struct pattern binds by its own name: `.Imported { settings, .. }`.
  for (const p of c.matchAll(/\b[A-Z]\w*\s*\{([^{}]*)\}/g))
    for (const part of p[1].split(',')) {
      const m = part.trim().match(/^(?:mut\s+|move\s+)?([a-z_]\w*)$/)
      if (m) out.add(m[1])
    }
  for (const h of c.matchAll(/\bfn\s+[\w.]+\s*(?:<[^>]*>)?\s*\(([^)]*)\)/g)) for (const m of h[1].matchAll(/(?:^|,)\s*(?:mut\s+|move\s+)?([a-z_]\w*)\s*:/g)) out.add(m[1])
  return out
}

// The workspace packages a source file names as `name.`, other than its own.
export function named(text, names, own) {
  const c = code(text)
  const local = bound(c)
  const out = new Set()
  for (const m of c.matchAll(/(?<![\w.$#])([a-z_][a-z0-9_]*)\.(?=[A-Za-z_])/g)) {
    if (names.has(m[1]) && m[1] !== own && !local.has(m[1])) out.add(m[1])
  }
  return out
}

// Every workspace package a source file names that its manifest does not declare: in `deps`,
// or for a test file also in `test_deps`.
export function undeclared(r, found) {
  const names = new Set(Object.entries(r.packages).map(([k, v]) => v.name ?? k))
  const errors = []
  for (const { file, text, sources = [] } of found) {
    const m = parse(text)
    const deps = m.deps.map((d) => d.name)
    const testDeps = deps.concat(m.testDeps.map((d) => d.name))
    for (const src of sources) {
      const allowed = src.file.endsWith('_tests.blood') ? testDeps : deps
      for (const n of named(src.text, names, m.name)) {
        if (!allowed.includes(n)) errors.push(src.file + ': uses ' + n + ', which ' + file + ' does not declare')
      }
    }
  }
  return errors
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
  const rel = (f) => path.relative(path.dirname(BLOOD), f)
  const found = manifests().map((f) => ({ file: rel(f), text: fs.readFileSync(f, 'utf8'), sources: sourcesOf(f).map((s) => ({ file: rel(s), text: fs.readFileSync(s, 'utf8') })) }))
  const errors = [...check(r, found), ...undeclared(r, found)]
  console.log(JSON.stringify({ manifests: found.map((f) => f.file), sources: found.reduce((n, f) => n + f.sources.length, 0), errors }, null, 1))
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
        '}\n',
      // Uses every package it declares, and names an undeclared one only where that is no use:
      // in a comment, in a string, and as a local of its own, a pattern's included.
      sources: [
        {
          file: k + '/' + k + '.blood',
          text:
            'namespace ' +
            (v.name ?? k) +
            '\n\n' +
            '// zz_undeclared.thing() is prose\n' +
            'pub fn f(zz_local: u64) -> str {\n' +
            (v.uses ?? []).map((u) => '    let _ = ' + (r.packages[u].name ?? u) + '.thing()\n').join('') +
            '    let zz_other = zz_local.min(1)\n' +
            '    if zz_local is .Some(Pair { zz_pattern, .. }) { let _ = zz_pattern.min(1) }\n' +
            '    "zz_undeclared.thing() is text, ${zz_other}"\n' +
            '}\n'
        }
      ]
    }))
    const all = (found) => [...check(r, found), ...undeclared(r, found)]
    // Planted names that are not workspace packages would pass for the wrong reason; make them ones.
    r.packages.zz_undeclared = { uses: [] }
    r.packages.zz_local = { uses: [] }
    r.packages.zz_other = { uses: [] }
    r.packages.zz_pattern = { uses: [] }
    const clean = all(made)
    if (clean.length) bad = true
    console.log((clean.length ? 'MISSED ' : 'ok ') + 'manifests made from the rows pass' + (clean.length ? ': ' + clean[0] : ''))
    const edit = (file, change) => made.map((f) => (f.file === file ? { ...f, text: change(f.text) } : f))
    const breaks = {
      'a dependency its row does not allow': () => edit('chat/package.blood', (t) => t.replace(dep('model'), dep('model') + '\n        ' + dep('lessons'))),
      'a test-only package in the app': () => edit('app/package.blood', (t) => t.replace(dep('model'), dep('model') + '\n        ' + dep('probe'))),
      'a test dependency its row does not allow': () => edit('shell/package.blood', (t) => t.replace(/\n\}\n$/, '\n    test_deps: [' + dep('fixtures') + ']\n}\n')),
      'a package with no row': () => edit('welcome/package.blood', (t) => t.replace('name: "welcome"', 'name: "greeter"')),
      'a dependency with no row': () => edit('lessons/package.blood', (t) => t.replace(dep('model'), dep('model') + ' ' + dep('notes2'))),
      'a source file using a package its manifest does not declare': () =>
        made.map((f) =>
          f.file === 'timer/package.blood' ? { ...f, sources: [{ ...f.sources[0], text: f.sources[0].text.replace('pub fn f(', 'pub fn g() -> u64 { lessons.count() }\n\npub fn f(') }] } : f
        ),
      'a test file using a test package its manifest does not declare': () =>
        made.map((f) =>
          f.file === 'shell/package.blood' ? { ...f, sources: [...f.sources, { file: 'shell/shell_tests.blood', text: 'namespace shell.shell_tests\n\ntest "x" { assert fixtures.ok() }\n' }] } : f
        )
    }
    for (const [name, change] of Object.entries(breaks)) {
      const changed = change()
      const same = changed.every((f, i) => f === made[i])
      const caught = same ? [] : all(changed)
      if (!caught.length) bad = true
      console.log((caught.length ? 'caught ' : 'MISSED ') + name + (caught.length ? ': ' + caught[0] : same ? ' (the planted change did not apply)' : ''))
    }
  }
  process.exit(bad ? 1 : 0)
}
