// Builds packages/testhost/e2e/probe.m into a test's own TMPDIR, for DYLD_INSERT_LIBRARIES.
import { spawnSync } from 'node:child_process'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const SOURCE = path.join(path.dirname(fileURLToPath(import.meta.url)), 'probe.m')

export function buildProbe(home) {
  const out = path.join(home, 'tmp', 'probe.dylib')
  const r = spawnSync('clang', ['-dynamiclib', '-fobjc-arc', '-framework', 'AppKit', '-o', out, SOURCE], { encoding: 'utf8' })
  if (r.status !== 0) throw new Error('could not build the probe library: ' + (r.stderr || r.stdout))
  return out
}

export const probeEnv = (home, mode) => ({ DYLD_INSERT_LIBRARIES: buildProbe(home), MINT_PROBE: mode })
