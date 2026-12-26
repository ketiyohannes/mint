// Calls each allowlisted function on every distinct input the tests gave it, under a fixed clock,
// and writes the answers as JSON, one file per module under the output folder.
import fs from 'node:fs'
import path from 'node:path'
import { vi } from 'vitest'
import { MODULES, fnSpec } from './allowlist.mjs'
import { fixClock } from './clock.mjs'
import { REPO, decode, encode, tidy } from './serialize.mjs'

// New ids count up in the order async work happens to run, which can change between runs; within
// one input they are renamed in order of first use, so the same input always reads the same.
function canonicalIds(text) {
  const seen = new Map()
  return text.replace(/\b([a-z]+)_([0-9a-f]{8}0000)\b/g, (id, prefix) => {
    if (!seen.has(id)) seen.set(id, prefix + '_' + String(seen.size + 1).padStart(12, '0'))
    return seen.get(id)
  })
}

function records() {
  const dir = process.env.GOLDEN_RECORD_DIR
  const by = {}
  for (const f of fs.readdirSync(dir).sort())
    for (const line of fs.readFileSync(path.join(dir, f), 'utf8').split('\n')) {
      if (!line) continue
      const r = JSON.parse(line)
      const k = (by[r.key] ??= { tests: new Map(), any: new Map(), tooBig: 0 })
      if (r.tooBig) {
        k.tooBig++
        continue
      }
      const text = canonicalIds(JSON.stringify(r.args))
      k.any.set(text, JSON.parse(text))
      if (r.tests) k.tests.set(text, JSON.parse(text))
    }
  return by
}

// HTML compared by meaning: elements, sorted attributes and text with runs of space collapsed;
// a KaTeX formula is kept as its TeX source.
function meaning(html) {
  const t = document.createElement('template')
  t.innerHTML = html
  const walk = (n) => {
    if (n.nodeType === 3) {
      const s = n.textContent.replace(/\s+/g, ' ')
      return s.trim() ? s : null
    }
    if (n.nodeType !== 1) return null
    const cls = n.getAttribute('class') ?? ''
    if (/(^|\s)katex(\s|$)/.test(cls)) {
      const tex = n.querySelector('annotation[encoding="application/x-tex"]')?.textContent ?? n.textContent
      return { math: tex, display: !!n.closest('.katex-display') }
    }
    if (/(^|\s)katex-display(\s|$)/.test(cls)) return [...n.childNodes].map(walk).find(Boolean) ?? null
    const attrs = Object.fromEntries([...n.attributes].map((a) => [a.name, a.value]).sort(([a], [b]) => (a < b ? -1 : 1)))
    const kids = [...n.childNodes].map(walk).filter((x) => x !== null)
    return [n.tagName.toLowerCase(), ...(Object.keys(attrs).length ? [attrs] : []), ...kids]
  }
  return [...t.content.childNodes].map(walk).filter((x) => x !== null)
}

// Jobs run against a harness that answers with each job's own Demo answer and keeps every request.
function capturing() {
  const requests = []
  return {
    requests,
    runtime: {
      id: 'demo',
      async run(req) {
        const { demo, onDelta, signal, cwd, ...rest } = req
        requests.push(rest)
        const answer = (await demo?.()) ?? {}
        if (answer.text) onDelta?.(answer.text)
        return { text: answer.text ?? JSON.stringify(answer.structured ?? null), structured: answer.structured }
      },
      async check() {
        return { ok: true, message: 'ok' }
      },
      async listModels() {
        return []
      },
      async dispose() {}
    }
  }
}

async function answer(call) {
  try {
    return { returns: await call() }
  } catch (e) {
    return { throws: { name: e?.name ?? typeof e, message: tidy(String(e?.message ?? e)) } }
  }
}

async function settingsUpdate(mod, args) {
  const dir = fs.mkdtempSync(path.join(fs.realpathSync(process.env.GOLDEN_RECORD_DIR), 'settings-'))
  try {
    const store = new mod.SettingsStore(dir, { available: () => true, encrypt: (s) => s, decrypt: (s) => s })
    return await answer(() => store.update(...args))
  } finally {
    fs.rmSync(dir, { recursive: true, force: true })
  }
}

// One constant and one case per line, so a changed answer shows as a changed line.
function layout(file) {
  const entries = (o, each) => Object.entries(o).map(([k, v]) => '  ' + JSON.stringify(k) + ': ' + each(v))
  const block = (rows) => (rows.length ? '{\n' + rows.join(',\n') + '\n }' : '{}')
  const fn = (f) => {
    const { cases, ...rest } = f
    const head = JSON.stringify(rest).slice(0, -1)
    return head + ', "cases": [' + (cases.length ? '\n' + cases.map((c) => '   ' + JSON.stringify(c)).join(',\n') + '\n  ' : '') + ']}'
  }
  return '{\n "module": ' + JSON.stringify(file.module) + ',\n "constants": ' + block(entries(file.constants, JSON.stringify)) + ',\n "functions": ' + block(entries(file.functions, fn)) + '\n}\n'
}

export async function replay(env) {
  fixClock()
  const by = records()
  const out = process.env.GOLDEN_OUT
  for (const m of MODULES.filter((x) => (x.env ?? 'node') === env)) {
    const mod = await import(path.join(REPO, m.path))
    const file = { module: m.path, constants: {}, functions: {} }
    for (const c of m.consts ?? []) file.constants[c] = encode(mod[c])
    const cases = async (key, from, call) => {
      const rec = by[m.path + '#' + key]
      const inputs = [...(rec?.[from === 'tests' ? 'tests' : 'any'] ?? new Map())].sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0))
      const list = []
      let unreplayable = 0
      for (const [text, args] of inputs) {
        // An instance was only named when recorded, so it cannot be rebuilt; a job's harness is swapped for a Demo one.
        if (text.includes('"$":"instance"') && !(m.jobs && !JSON.stringify(args.slice(1)).includes('"$":"instance"'))) {
          unreplayable++
          continue
        }
        let seed = 1
        vi.spyOn(Math, 'random').mockImplementation(() => ((seed = (seed * 16807) % 2147483647) - 1) / 2147483646)
        list.push({ args, ...(await call(decode(args))) })
      }
      file.functions[key] = { from, ...(unreplayable ? { unreplayable } : {}), ...(rec?.tooBig ? { tooBig: rec.tooBig } : {}), cases: list }
    }
    for (const f of (m.fns ?? []).map(fnSpec))
      await cases(f.name, f.from, async (args) => {
        if (m.jobs && args[0] && typeof args[0] === 'object' && 'runtime' in args[0]) {
          const cap = capturing()
          const res = await answer(() => mod[f.name]({ ...args[0], runtime: cap.runtime }, ...args.slice(1)))
          return { ...encode(res), requests: encode(cap.requests) }
        }
        const res = await answer(() => mod[f.name](...args))
        if (f.html && typeof res.returns === 'string') return { returns: meaning(res.returns) }
        return encode(res)
      })
    for (const [cls, methods] of Object.entries(m.classes ?? {})) for (const meth of methods) await cases(cls + '.' + meth, 'any', async (args) => encode(await settingsUpdate(mod, args)))
    if (m.schemas) {
      const { toStrictJsonSchema } = await import(path.join(REPO, 'src/main/jobs/run.ts'))
      for (const [name, schema] of Object.entries(mod))
        if (name.endsWith('Schema') && typeof schema?.safeParse === 'function') {
          file.constants[name] = toStrictJsonSchema(schema)
          await cases(name + '.safeParse', 'any', async ([input]) => {
            const r = schema.safeParse(input)
            return encode(r.success ? { accepts: r.data } : { refuses: r.error.issues.map((i) => ({ path: i.path, code: i.code, message: i.message })) })
          })
        }
    }
    const target = path.join(out, m.path.replace(/\.tsx?$/, '.json'))
    fs.mkdirSync(path.dirname(target), { recursive: true })
    fs.writeFileSync(target, layout(file))
  }
}
