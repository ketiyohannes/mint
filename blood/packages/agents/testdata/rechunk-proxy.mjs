#!/usr/bin/env node
// Copied from the providers spike (mint-plan-3/providers/fixtures/rechunk-proxy.mjs) unchanged
// but for this note, so the Blood tests run in a copy of blood/ alone.
// Runs the fake app-server given as argv[2] and forwards its stdout so that every chunk holding a
// multibyte UTF-8 character is cut right after that character's first byte, with a pause between
// the two writes. stdin passes through unchanged. Extra args are passed on (process markers).
import { spawn } from 'node:child_process'

const [script, ...rest] = process.argv.slice(2)
const child = spawn(process.execPath, [script, 'app-server', ...rest], { stdio: ['pipe', 'pipe', 'inherit'] })
process.stdin.pipe(child.stdin)
let queue = Promise.resolve()
const sleep = (ms) => new Promise((r) => setTimeout(r, ms))
child.stdout.on('data', (buf) => {
  queue = queue.then(async () => {
    const i = buf.findIndex((b) => b >= 0xc0)
    if (i < 0) {
      process.stdout.write(buf)
      return
    }
    process.stdout.write(buf.subarray(0, i + 1))
    await sleep(4)
    process.stdout.write(buf.subarray(i + 1))
  })
})
child.on('exit', (code, signal) => queue.then(() => process.exit(code ?? (signal ? 128 : 1))))
