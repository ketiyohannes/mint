#!/usr/bin/env node
// Turns what a real claude wrote on stdout into a recording for testdata/claude-recorded/: the
// run's folder becomes /tmp/mint-run, every id becomes a fixed one, and the home folder, user
// name, process ids, sockets, times and costs are replaced. Usage: sanitize.mjs RUN IN OUT
import fs from 'node:fs'
import os from 'node:os'

const [run, input, output] = process.argv.slice(2)
const ids = new Map()
const fixed = (u) => {
  if (!ids.has(u)) ids.set(u, `00000000-0000-4000-8000-${String(ids.size + 1).padStart(12, '0')}`)
  return ids.get(u)
}
const esc = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')
const user = os.userInfo().username
let text = fs.readFileSync(input, 'utf8')
text = text.replace(new RegExp(esc(run), 'g'), '/tmp/mint-run')
text = text.replace(new RegExp(esc(run.replace(/[^A-Za-z0-9]/g, '-')), 'g'), '-tmp-mint-run')
text = text.replace(new RegExp(esc(os.homedir()), 'g'), '/Users/learner')
text = text.replace(new RegExp(esc(user), 'g'), 'learner')
text = text.replace(/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/g, fixed)
text = text.replace(/"pid":\d+/g, '"pid":1000').replace(/cc-socks\/\d+\.sock/g, 'cc-socks/1000.sock')
text = text.replace(/"(timestamp|written_at)":"[^"]*"/g, '"$1":"2026-01-01T00:00:00.000Z"')
text = text.replace(/"(duration_ms|duration_api_ms|ttft_ms|ttft_stream_ms|time_to_request_ms|first_content_frame_ms|retry_delay_ms)":[0-9.]+/g, '"$1":0')
for (const line of text.split('\n')) if (line.trim()) JSON.parse(line)
if (new RegExp(`${esc(user)}|${esc(os.homedir())}|mint-try`).test(text)) throw new Error('something personal is left')
fs.writeFileSync(output, text)
