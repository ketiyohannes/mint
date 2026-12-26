import { resolve } from 'node:path'
import { defineConfig } from 'vitest/config'

const repo = resolve(import.meta.dirname, '../../../..')

export default defineConfig({
  root: repo,
  resolve: {
    alias: {
      '@shared': resolve(repo, 'src/shared'),
      '@renderer': resolve(repo, 'src/renderer/src')
    }
  },
  test: {
    include: ['blood/packages/model/testdata/generate.test.ts'],
    environment: 'node',
    testTimeout: 120000
  }
})
