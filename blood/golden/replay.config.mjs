// The replay run: only blood/golden's own replay files, which call the real modules on the
// recorded inputs with the clock and random numbers fixed. mergeConfig would add the replay files
// to the unit tests' include, so the include is set after the merge.
import { resolve } from 'node:path'
import { defineConfig, mergeConfig } from 'vitest/config'
import base from '../../vitest.config.ts'

const config = mergeConfig(
  base,
  defineConfig({
    root: resolve(import.meta.dirname, '../..'),
    test: {
      reporters: ['dot'],
      testTimeout: 600000
    }
  })
)
config.test.include = ['blood/golden/replay.*.golden.mjs']

export default config
