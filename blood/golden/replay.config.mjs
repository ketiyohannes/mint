// The replay run: only blood/golden's own replay files, which call the real modules on the
// recorded inputs with the clock and random numbers fixed.
import { resolve } from 'node:path'
import { defineConfig, mergeConfig } from 'vitest/config'
import base from '../../vitest.config.ts'

export default mergeConfig(
  base,
  defineConfig({
    root: resolve(import.meta.dirname, '../..'),
    test: {
      include: ['blood/golden/replay.*.golden.mjs'],
      reporters: ['dot'],
      testTimeout: 600000
    }
  })
)
