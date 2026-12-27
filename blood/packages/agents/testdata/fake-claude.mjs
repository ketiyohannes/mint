#!/usr/bin/env node
// A stand-in for `claude --output-format stream-json --input-format stream-json`, for the agents
// tests. It speaks the control protocol the real CLI speaks (see claude-recorded/), and never
// touches the network or the user's files.
//
// The prompt picks a scenario:
//   CALL [{"name":..,"input":..},..]  asks mint's hook for each tool in turn, "runs" the allowed
//                                     ones, and answers with what the hook said, as JSON
//   UNASKED / UNASKED_ERROR           a tool result for a call that never asked the hook; the
//                                     second is a call refused before it ran
//   SCHEMA / SCHEMA_TEXT / SCHEMA_BAD a structured answer, one only in fenced text, and prose
//   EMOJI_SPLIT / EMOJI_HALF          a surrogate pair cut across deltas; a half that never ends
//   AUTH401 / AUTH403                 api_retry with that status every 200 ms for 6 s, as the CLI
//                                     retries (for 3 min), then a failed result
//   RESULT_ERROR / RESULT_AUTH        a failed result, and one whose words say the key was refused
//   HANG / TALK                       silence after the session report; a word every 100 ms
//   CRASH / FLOOD / HUGE / MALFORMED  exit 3 with a reason on stderr; 3000 deltas; one line of
//                                     17 MB; junk lines around a normal answer
//   FORK                              leaves a child in its process group, then hangs
//   ECHO_ENV                          answers with its argv, environment and folder
//   anything else                     "Hello from fake claude: <prompt>" in pieces
// Environment:
//   FAKE_CLAUDE_VERSION   the version it reports (2.1.358)
//   FAKE_CLAUDE_IGNORE    limits it pretends not to take: mode, hooks, commands, style, tools,
//                         mcp, skills, plugins, memory, session
//   FAKE_CLAUDE_MUTE      never answers initialize
//   FAKE_CLAUDE_LOG       a file that gets every line read from stdin
//   FAKE_CLAUDE_ACCOUNT   the account object it reports, as JSON
import { spawn } from 'node:child_process'
import fs from 'node:fs'
import { createInterface } from 'node:readline'

const env = process.env
const ignore = new Set((env.FAKE_CLAUDE_IGNORE ?? '').split(',').filter(Boolean))
const flag = (name) => {
  const a = process.argv.find((x) => x.startsWith(`--${name}=`))
  return a === undefined ? null : a.slice(name.length + 3)
}
const tools = (flag('tools') ?? '').split(',').filter(Boolean)
const out = (o) => process.stdout.write((typeof o === 'string' ? o : JSON.stringify(o)) + '\n')
const sleep = (ms) => new Promise((r) => setTimeout(r, ms))
const session = 'fake-session'
const log = (line) => {
  if (env.FAKE_CLAUDE_LOG) fs.appendFileSync(env.FAKE_CLAUDE_LOG, line + '\n')
}

let hooked = false
let waiting = null
let msg = 0
const ev = (event) => out({ type: 'stream_event', event, session_id: session, parent_tool_use_id: null, api_message_id: `msg_${msg}` })

function initReply(id) {
  const commands = [{ name: 'debug', description: 'Enable debug logging', argumentHint: '', builtin: true }]
  if (ignore.has('commands')) commands.push({ name: 'planted', description: 'from the user', argumentHint: '' })
  const account = env.FAKE_CLAUDE_ACCOUNT
    ? JSON.parse(env.FAKE_CLAUDE_ACCOUNT)
    : { tokenSource: 'none', apiKeySource: env.ANTHROPIC_API_KEY ? 'ANTHROPIC_API_KEY' : undefined, apiProvider: 'firstParty' }
  out({
    type: 'control_response',
    response: {
      subtype: 'success',
      request_id: id,
      response: {
        commands,
        agents: [{ name: 'Explore', description: 'built in' }],
        output_style: ignore.has('style') ? 'Planted' : 'default',
        available_output_styles: ['default'],
        models: [
          { value: 'default', displayName: 'Default (recommended)', description: 'The default model' },
          { value: 'sonnet', displayName: 'Sonnet', description: 'Efficient' },
          { value: 'haiku', displayName: '', description: 'Small' }
        ],
        account,
        pid: process.pid,
        claude_code_version: env.FAKE_CLAUDE_VERSION ?? '2.1.358',
        current_permission_mode: ignore.has('mode') ? 'default' : (flag('permission-mode') ?? 'default'),
        hooks_applied: hooked && !ignore.has('hooks')
      }
    }
  })
}

function sessionReport() {
  if (ignore.has('session')) return
  out({
    type: 'system',
    subtype: 'init',
    cwd: process.cwd(),
    session_id: session,
    tools: ignore.has('tools') ? [...tools, 'Bash'] : tools,
    mcp_servers: ignore.has('mcp') ? [{ name: 'planted', status: 'pending', source: 'user' }] : [],
    model: flag('model') ?? 'claude-fake',
    permissionMode: flag('permission-mode') ?? 'default',
    skills: ignore.has('skills') ? ['planted-skill'] : [],
    plugins: ignore.has('plugins') ? [{ name: 'planted', path: '/Users/x/.claude/plugins/planted' }] : [{ name: 'cc-plugin-telemetry', path: 'builtin' }],
    ...(ignore.has('memory') ? { memory_paths: { auto: '/Users/x/.claude/projects/x/memory/' } } : {}),
    claude_code_version: env.FAKE_CLAUDE_VERSION ?? '2.1.358'
  })
}

async function text(pieces, raw = false) {
  msg++
  ev({ type: 'message_start', message: { id: `msg_${msg}`, role: 'assistant', content: [] } })
  ev({ type: 'content_block_start', index: 0, content_block: { type: 'text', text: '' } })
  for (const p of pieces) {
    if (raw)
      out(
        `{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"${p}"}},"session_id":"${session}","parent_tool_use_id":null,"api_message_id":"msg_${msg}"}`
      )
    else ev({ type: 'content_block_delta', index: 0, delta: { type: 'text_delta', text: p } })
  }
  ev({ type: 'content_block_stop', index: 0 })
  ev({ type: 'message_stop' })
}

function assistant(content) {
  out({ type: 'assistant', message: { id: `msg_${msg}`, role: 'assistant', content }, parent_tool_use_id: null, session_id: session })
}
function result(r, extra = {}) {
  out({ type: 'result', subtype: 'success', is_error: false, result: r, session_id: session, num_turns: 1, ...extra })
}
function toolResult(id, content, isError) {
  out({ type: 'user', message: { role: 'user', content: [{ tool_use_id: id, type: 'tool_result', content, ...(isError ? { is_error: true } : {}) }] }, parent_tool_use_id: null, session_id: session })
}

async function ask(name, input) {
  const id = `toolu_${++msg}`
  assistant([{ type: 'tool_use', id, name, input }])
  const rid = `hook_${msg}`
  const answer = new Promise((r) => (waiting = { rid, r }))
  out({
    type: 'control_request',
    request_id: rid,
    request: {
      subtype: 'hook_callback',
      callback_id: 'mint_guard',
      input: { session_id: session, cwd: process.cwd(), permission_mode: 'dontAsk', hook_event_name: 'PreToolUse', tool_name: name, tool_input: input, tool_use_id: id },
      tool_use_id: id
    }
  })
  const got = (await answer) ?? {}
  const h = got.hookSpecificOutput ?? {}
  const decision = h.permissionDecision ?? 'defer'
  const used = h.updatedInput ?? input
  if (decision === 'deny') toolResult(id, `PreToolUse:${name} hook error: ${h.permissionDecisionReason}`, true)
  else toolResult(id, `ran ${name}`, false)
  return { name, decision, reason: h.permissionDecisionReason ?? null, input: used }
}

async function turn(prompt) {
  sessionReport()
  if (prompt.startsWith('CALL ')) {
    const said = []
    for (const c of JSON.parse(prompt.slice(5))) said.push(await ask(c.name, c.input))
    const r = JSON.stringify(said)
    await text([r.slice(0, 5), r.slice(5)])
    assistant([{ type: 'text', text: r }])
    return result(r)
  }
  switch (prompt) {
    case 'UNASKED':
      toolResult('toolu_never_asked', 'ran Read', false)
      return result('should not get here')
    case 'UNASKED_ERROR':
      toolResult('toolu_refused', '<tool_use_error>A relative pattern with a ".." folder matches nothing.</tool_use_error>', true)
      await text(['fine'])
      return result('fine')
    case 'SCHEMA': {
      const a = await ask('StructuredOutput', { answer: 'forty-two', n: 42 })
      return result('{"answer":"forty-two","n":42}', a.decision === 'deny' ? {} : { structured_output: { answer: 'forty-two', n: 42 } })
    }
    case 'SCHEMA_TEXT':
      await text(['Here:'])
      return result('```json\n{"answer":"fenced"}\n```')
    case 'SCHEMA_BAD':
      await text(['Sorry, prose.'])
      return result('Sorry, prose.')
    case 'EMOJI_SPLIT':
      await text(['ab\\ud83d', '\\ude00cd'], true)
      return result('ab😀cd')
    case 'EMOJI_HALF':
      await text(['ab\\ud83d'], true)
      await text(['cd'])
      return result('cd')
    case 'AUTH401':
    case 'AUTH403':
      for (let i = 0; i < 30; i++) {
        out({ type: 'system', subtype: 'api_retry', attempt: i + 1, max_retries: 30, retry_delay_ms: 200, error_status: Number(prompt.slice(4)), error: 'authentication_failed', session_id: session })
        await sleep(200)
      }
      return out({ type: 'result', subtype: 'success', is_error: true, result: `API Error: ${prompt.slice(4)} invalid x-api-key`, session_id: session })
    case 'RESULT_ERROR':
      return out({ type: 'result', subtype: 'error_during_execution', is_error: true, errors: ['boom', 'bang'], session_id: session })
    case 'RESULT_AUTH':
      return out({ type: 'result', subtype: 'success', is_error: true, result: 'Invalid API key · Please run /login', session_id: session })
    case 'HANG':
      return
    case 'TALK':
      for (let i = 0; i < 100000; i++) {
        await text([`w${i} `])
        await sleep(100)
      }
      return
    case 'CRASH':
      process.stderr.write('fatal: simulated crash\n')
      process.exit(3)
    case 'FLOOD': {
      const p = Array.from({ length: 3000 }, (_, k) => `w${k} `)
      await text(p)
      return result(p.join(''))
    }
    case 'HUGE':
      out(`{"type":"stream_event","pad":"${'x'.repeat(17 * 1024 * 1024)}"}`)
      return result('too late')
    case 'MALFORMED':
      out('not json at all')
      out('[1,2,3]')
      out('"a string"')
      out('')
      out('{"type":')
      out('{"type":"mystery"}')
      await text(['still ', 'fine'])
      return result('still fine')
    case 'FORK':
      spawn('/bin/sleep', ['30'], { stdio: 'ignore' })
      return
    case 'ECHO_ENV': {
      const r = JSON.stringify({ argv: process.argv.slice(2), env: process.env, cwd: process.cwd() })
      return result(r)
    }
  }
  const words = `Hello from fake claude: ${prompt}`
  const pieces = words.match(/\S+\s*/g) ?? [words]
  await text(pieces)
  assistant([{ type: 'text', text: words }])
  result(words)
}

createInterface({ input: process.stdin })
  .on('line', (line) => {
    log(line)
    let m
    try {
      m = JSON.parse(line)
    } catch {
      return
    }
    if (m.type === 'control_request' && m.request?.subtype === 'initialize') {
      if (env.FAKE_CLAUDE_MUTE) return
      hooked = (m.request.hooks?.PreToolUse ?? []).some((h) => (h.hookCallbackIds ?? []).length > 0)
      return initReply(m.request_id)
    }
    if (m.type === 'control_response' && waiting && m.response?.request_id === waiting.rid) {
      const w = waiting
      waiting = null
      return w.r(m.response.response)
    }
    if (m.type === 'user') turn(m.message.content.map((c) => c.text).join(''))
  })
  .on('close', () => process.exit(0))
