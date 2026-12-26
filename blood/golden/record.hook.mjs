// Writes down each call to an allowlisted export, with its inputs, before the call can change them.
// record.config.mjs rewrites each allowlisted module to call through here.
import fs from 'node:fs'
import path from 'node:path'
import { encode } from './serialize.mjs'

const LIMIT = 1 << 21

// Called from a wrapper that was called by the code under test; 2 is that code's frame below this one.
function note(key, args, stack) {
  const out = path.join(process.env.GOLDEN_RECORD_DIR, 'calls-' + process.pid + '.jsonl')
  const caller = stack.split('\n')[3] ?? ''
  const line = JSON.stringify({ key, tests: caller.includes('/tests/unit/'), args: encode(args) })
  fs.appendFileSync(out, (line.length > LIMIT ? JSON.stringify({ key, tooBig: line.length }) : line) + '\n')
}

// Stack frames: 0 Error, 1 goldenCall, 2 the exported wrapper, 3 its caller.
export function goldenCall(key, real, self, args) {
  note(key, args, new Error().stack)
  return real.apply(self, args)
}

export function goldenWrapMethod(key, cls, name) {
  const real = cls.prototype[name]
  cls.prototype[name] = function (...args) {
    return goldenCall(key, real, this, args)
  }
}

export function goldenWrapSchema(key, schema) {
  const real = schema.safeParse
  schema.safeParse = function (...args) {
    return goldenCall(key, real, schema, args)
  }
}
