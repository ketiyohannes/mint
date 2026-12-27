// One JSON form for recorded inputs and answers: values JSON cannot hold are tagged, and paths
// that differ between machines or runs are written as <repo> and <tmp>.
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

export const REPO = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..')
const TMP = [...new Set([os.tmpdir(), fs.realpathSync(os.tmpdir()), '/private/tmp', '/tmp'])].sort((a, b) => b.length - a.length)
const escape = (s) => s.replace(/[.*+?^$()|[\]\\{}]/g, '\\$&')
const TMP_RE = new RegExp('(' + TMP.map(escape).join('|') + ')/(mint|vitest|tmp)[^/\\s"\'\x60]*', 'g')
const REPO_RE = new RegExp(escape(REPO), 'g')

export const tidy = (s) => s.replace(REPO_RE, '<repo>').replace(TMP_RE, '<tmp>')

// New ids count up in the order async work happens to run, which can change between runs; within
// one input they are renamed in order of first use, so the same input always reads the same.
export function canonicalIds(text) {
  const seen = new Map()
  return text.replace(/\b([a-z]+)_([0-9a-f]{8}0000)\b/g, (id, prefix) => {
    if (!seen.has(id)) seen.set(id, prefix + '_' + String(seen.size + 1).padStart(12, '0'))
    return seen.get(id)
  })
}

export function encode(v, up = []) {
  if (v === undefined) return { $: 'undefined' }
  if (typeof v === 'number') return Number.isFinite(v) ? (Object.is(v, -0) ? 0 : v) : { $: 'number', v: String(v) }
  if (typeof v === 'string') return tidy(v)
  if (typeof v === 'bigint') return { $: 'bigint', v: String(v) }
  if (typeof v === 'function') return { $: 'function' }
  if (typeof v === 'symbol') return { $: 'symbol', v: String(v.description) }
  if (v === null || typeof v !== 'object') return v
  if (up.includes(v)) return { $: 'cycle' }
  const inner = (x) => encode(x, [...up, v])
  const tagOf = Object.prototype.toString.call(v)
  if (tagOf === '[object Date]') return { $: 'date', v: Number.isNaN(v.getTime()) ? 'invalid' : v.toISOString() }
  if (v instanceof Map) return { $: 'map', v: [...v].map(([k, x]) => [inner(k), inner(x)]) }
  if (v instanceof Set) return { $: 'set', v: [...v].map(inner) }
  if (v instanceof RegExp) return { $: 'regexp', v: String(v) }
  if (ArrayBuffer.isView(v)) return { $: 'bytes', v: Buffer.from(v.buffer, v.byteOffset, v.byteLength).toString('base64') }
  if (v instanceof ArrayBuffer) return { $: 'bytes', v: Buffer.from(v).toString('base64') }
  if (v instanceof Error) return { $: 'error', name: v.name, message: tidy(v.message), ...(v.kind ? { kind: v.kind } : {}) }
  if (typeof AbortSignal !== 'undefined' && v instanceof AbortSignal) return { $: 'signal', aborted: v.aborted }
  if (typeof Promise !== 'undefined' && v instanceof Promise) return { $: 'promise' }
  if (Array.isArray(v)) return v.map(inner)
  // Only plain data is written out; an instance (a DOM node, an editor language) is named, not walked.
  const proto = Object.getPrototypeOf(v)
  if (proto !== null && proto !== Object.prototype && Object.getPrototypeOf(proto) !== null) return { $: 'instance', of: v.constructor?.name ?? 'unknown' }
  const out = {}
  for (const k of Object.keys(v)) out[k] = inner(v[k])
  return '$' in out ? { $: 'object', v: out } : out
}

export function decode(v) {
  if (Array.isArray(v)) return v.map(decode)
  if (!v || typeof v !== 'object') return v
  switch (v.$) {
    case undefined: {
      const out = {}
      for (const k of Object.keys(v)) out[k] = decode(v[k])
      return out
    }
    case 'undefined':
      return undefined
    case 'number':
      return Number(v.v)
    case 'bigint':
      return BigInt(v.v)
    case 'function':
      return () => undefined
    case 'date':
      return new Date(v.v === 'invalid' ? NaN : v.v)
    case 'map':
      return new Map(v.v.map(([k, x]) => [decode(k), decode(x)]))
    case 'set':
      return new Set(v.v.map(decode))
    case 'regexp': {
      const m = /^\/(.*)\/(\w*)$/s.exec(v.v)
      return new RegExp(m[1], m[2])
    }
    case 'bytes':
      return new Uint8Array(Buffer.from(v.v, 'base64'))
    case 'error':
      return Object.assign(new Error(v.message), { name: v.name })
    case 'signal': {
      const c = new AbortController()
      if (v.aborted) c.abort()
      return c.signal
    }
    case 'object':
      return decode(v.v)
    default:
      return v
  }
}
