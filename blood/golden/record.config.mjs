// The recording run: mint's own vitest config and its unit tests, minus the live ones. A plugin
// rewrites each allowlisted module as it loads, so its exports call through record.hook.mjs; src/
// on disk is never touched, and the tests' own mocks work as they always do.
import { resolve } from 'node:path'
import { defineConfig, mergeConfig } from 'vitest/config'
import base from '../../vitest.config.ts'
import { MODULES, fnSpec } from './allowlist.mjs'

const repo = resolve(import.meta.dirname, '../..')
const hook = resolve(import.meta.dirname, 'record.hook.mjs')

function record() {
  const byFile = new Map(MODULES.map((m) => [resolve(repo, m.path), m]))
  return {
    name: 'golden-record',
    enforce: 'post',
    transform(code, id) {
      const m = byFile.get(id.split('?')[0])
      if (!m) return null
      let out = code
      const tail = []
      for (const f of (m.fns ?? []).map(fnSpec)) {
        // Both declarations hoist, so module code that calls the export while it loads still works.
        const decl = new RegExp('export (async )?function ' + f.name + '\\b')
        if (!decl.test(out)) throw new Error('golden: ' + m.path + ' has no exported function ' + f.name)
        const key = JSON.stringify(m.path + '#' + f.name)
        out = out.replace(
          decl,
          (_, a = '') => 'export function ' + f.name + '(...args) {\n  return goldenCall(' + key + ', ' + f.name + '__golden, this, args)\n}\n' + a + 'function ' + f.name + '__golden'
        )
      }
      for (const [cls, methods] of Object.entries(m.classes ?? {}))
        for (const meth of methods) tail.push('goldenWrapMethod(' + JSON.stringify(m.path + '#' + cls + '.' + meth) + ', ' + cls + ', ' + JSON.stringify(meth) + ')')
      if (m.schemas) for (const [, name] of out.matchAll(/export const (\w+Schema) =/g)) tail.push('goldenWrapSchema(' + JSON.stringify(m.path + '#' + name + '.safeParse') + ', ' + name + ')')
      return { code: 'import { goldenCall, goldenWrapMethod, goldenWrapSchema } from ' + JSON.stringify(hook) + '\n' + out + '\n' + tail.join('\n') + '\n', map: null }
    }
  }
}

export default mergeConfig(
  base,
  defineConfig({
    root: repo,
    plugins: [record()],
    test: {
      exclude: ['**/node_modules/**', 'tests/unit/**/*.live.test.ts', 'tests/unit/live-harness.test.ts'],
      setupFiles: [resolve(import.meta.dirname, 'record.setup.mjs')],
      reporters: ['dot']
    }
  })
)
