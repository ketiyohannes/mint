// Inputs to replay beyond the ones the unit tests give: one file per module under
// blood/golden/inputs/, at the module's path with .mjs, so slices adding inputs for different
// modules never touch the same file. See usage() in golden.mjs for how to write one.
import fs from 'node:fs'
import path from 'node:path'
import { pathToFileURL } from 'node:url'
import { MODULES, fnSpec } from './allowlist.mjs'
import { REPO, canonicalIds, encode } from './serialize.mjs'

const DIR = path.join(REPO, 'blood/golden/inputs')

// The names replay answers under in a module: functions, Class.method, and per schema
// XSchema.safeParse on a value and XSchema.fromText on raw JSON text.
function names(m) {
  const out = (m.fns ?? []).map((f) => fnSpec(f).name)
  for (const [cls, methods] of Object.entries(m.classes ?? {})) for (const meth of methods) out.push(cls + '.' + meth)
  if (m.schemas) for (const [, s] of fs.readFileSync(path.join(REPO, m.path), 'utf8').matchAll(/export const (\w+Schema) =/g)) out.push(s + '.safeParse', s + '.fromText')
  return out
}

// Raw JSON text is kept as bytes so it reaches the Blood tests exactly, invalid UTF-8 included.
function jsonText(args, at) {
  const [text] = args
  if (args.length !== 1) throw new Error(at + ' must be one text')
  if (Object.prototype.toString.call(text) === '[object Uint8Array]') return [text]
  if (typeof text !== 'string') throw new Error(at + ' is not a string or a Uint8Array')
  if (!text.isWellFormed()) throw new Error(at + ' has a lone surrogate, which UTF-8 cannot hold; give the bytes instead')
  return [new TextEncoder().encode(text)]
}

// Every extra input, by "module#name", each as the canonical JSON text replay keys inputs by,
// its arguments in recorded form, and where it was written.
export async function loadInputs() {
  const byKey = new Map()
  const rels = fs.existsSync(DIR) ? fs.readdirSync(DIR, { recursive: true }).filter((f) => !fs.statSync(path.join(DIR, f)).isDirectory()) : []
  for (const rel of rels.map((f) => f.split(path.sep).join('/')).sort()) {
    const where = 'blood/golden/inputs/' + rel
    const m = rel.endsWith('.mjs') && MODULES.find((x) => x.path.replace(/\.tsx?$/, '') === rel.slice(0, -4))
    if (!m) throw new Error(where + ': no module ' + rel.replace(/\.mjs$/, '.ts') + ' in blood/golden/allowlist.mjs')
    const known = names(m)
    const file = (await import(pathToFileURL(path.join(DIR, rel)).href)).default
    if (!file || typeof file !== 'object') throw new Error(where + ': the default export must map function names to lists of inputs')
    for (const [name, inputs] of Object.entries(file)) {
      if (!known.includes(name)) throw new Error(where + ': ' + m.path + ' has no function ' + name + ' in blood/golden/allowlist.mjs (known: ' + known.join(', ') + ')')
      if (!Array.isArray(inputs)) throw new Error(where + ': ' + name + ' must be a list of inputs')
      const seen = new Map()
      inputs.forEach((args, i) => {
        const at = where + ': ' + name + ' input ' + (i + 1)
        if (!Array.isArray(args)) throw new Error(at + ' must be a list of arguments')
        const text = canonicalIds(JSON.stringify(encode(name.endsWith('.fromText') ? jsonText(args, at) : args)))
        if (seen.has(text)) throw new Error(at + ' repeats input ' + seen.get(text).n)
        seen.set(text, { at, n: i + 1 })
      })
      byKey.set(
        m.path + '#' + name,
        [...seen].map(([text, { at }]) => ({ text, args: JSON.parse(text), at }))
      )
    }
  }
  return byKey
}
