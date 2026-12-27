#!/usr/bin/env node
// Drives one claude process over stream-json as mint does (initialize with mint's hook, then
// the prompt) and writes every line it prints on stdout to OUT, for real/claude --record.
// The hook defers each tool, except that with RECORD_DOMAINS it allows WebSearch limited to
// those domains. RECORD_SCHEMA is the schema sent with initialize. A 401 or 403 retry ends the
// process, as mint does. Usage: node record.mjs OUT CWD PROMPT BIN ARGS...
import { spawn } from 'node:child_process'
import fs from 'node:fs'
import { createInterface } from 'node:readline'

const [out, cwd, prompt, bin, ...args] = process.argv.slice(2)
const env = { ...process.env }
delete env.RECORD_DOMAINS
delete env.RECORD_SCHEMA
const child = spawn(bin, args, { cwd, stdio: ['pipe', 'pipe', 'pipe'], env })
const w = fs.createWriteStream(out)
const send = (o) => child.stdin.write(JSON.stringify(o) + '\n')
const domains = process.env.RECORD_DOMAINS ? process.env.RECORD_DOMAINS.split(',') : null
child.stderr.resume()
let prompted = false
createInterface({ input: child.stdout }).on('line', (l) => {
  w.write(l + '\n')
  let m
  try {
    m = JSON.parse(l)
  } catch {
    return
  }
  if (m.type === 'control_response' && !prompted) {
    prompted = true
    send({ type: 'user', session_id: '', message: { role: 'user', content: [{ type: 'text', text: prompt }] }, parent_tool_use_id: null })
  }
  if (m.type === 'control_request') {
    const r = m.request
    if (r.subtype !== 'hook_callback') {
      send({ type: 'control_response', response: { subtype: 'error', request_id: m.request_id, error: 'unsupported' } })
      return
    }
    const i = r.input
    let resp = {}
    if (i.tool_name === 'WebSearch' && domains)
      resp = { hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'allow', updatedInput: { query: i.tool_input.query, allowed_domains: domains } } }
    send({ type: 'control_response', response: { subtype: 'success', request_id: m.request_id, response: resp } })
  }
  if (m.type === 'result') child.stdin.end()
  if (m.type === 'system' && m.subtype === 'api_retry' && (m.error_status === 401 || m.error_status === 403)) child.kill('SIGKILL')
})
const schema = process.env.RECORD_SCHEMA ? { jsonSchema: JSON.parse(process.env.RECORD_SCHEMA) } : {}
send({
  request_id: 'mint_init',
  type: 'control_request',
  request: { subtype: 'initialize', hooks: { PreToolUse: [{ hookCallbackIds: ['mint_guard'] }] }, ...schema, systemPrompt: ['You are a tutor.'] }
})
const t = setTimeout(() => child.kill('SIGKILL'), 30000)
child.on('exit', () => {
  clearTimeout(t)
  w.end()
})
