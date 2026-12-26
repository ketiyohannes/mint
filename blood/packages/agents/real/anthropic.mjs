#!/usr/bin/env node
// A stand-in for the Anthropic Messages API on 127.0.0.1, for packages/agents/real/claude only.
// It logs every request as one JSON line (method, path, key seen, tools offered, the system
// prompt, the first user text, and every PLANTED-...-MARKER word anywhere in the request) and picks what to answer from words in the first user text:
//   READ:<path>             a Read tool call, then a report of the tool result
//   GLOB:<pattern>[@<path>] a Glob tool call
//   GREP:<pattern>@<path>   a Grep tool call
//   FETCH:<url>             a WebFetch tool call
//   SEARCH:<query>          a WebSearch tool call
//   TOOL:<name>             a call of any tool, with empty input
//   SCHEMA                  a StructuredOutput call {answer, n}
//   EMOJI                   a text answer with an emoji whose halves arrive in two deltas
//   HANG                    a word every 150 ms for a minute
//   AUTH401                 401 authentication_error
//   otherwise               "Hello from the stand-in." in four deltas
// Usage: node anthropic.mjs <portfile> <logfile>
import http from 'node:http'
import fs from 'node:fs'

const [portFile, logFile] = process.argv.slice(2)
const log = (o) => fs.appendFileSync(logFile, JSON.stringify({ t: Date.now(), ...o }) + '\n')
const sleep = (ms) => new Promise((r) => setTimeout(r, ms))
let n = 0

const textOf = (c) =>
  typeof c === 'string'
    ? c
    : (c ?? [])
        .filter((b) => b.type === 'text')
        .map((b) => b.text)
        .join('\n')
const systemText = (s) => (typeof s === 'string' ? s : (s ?? []).map((b) => b.text ?? '').join('\n'))
function firstUserText(msgs) {
  for (const m of msgs ?? [])
    if (m.role === 'user') {
      const t = textOf(m.content)
      if (t.trim()) return t
    }
  return ''
}
function lastToolResult(msgs) {
  const last = (msgs ?? []).at(-1)
  if (!last || last.role !== 'user' || typeof last.content === 'string') return null
  return last.content.find((b) => b.type === 'tool_result') ?? null
}

function sse(res, ev, data) {
  res.write(`event: ${ev}\ndata: ${JSON.stringify({ type: ev, ...data })}\n\n`)
}

async function stream(res, body, plan) {
  res.writeHead(200, { 'content-type': 'text/event-stream', 'cache-control': 'no-cache', 'request-id': `req_${++n}` })
  sse(res, 'message_start', {
    message: { id: `msg_${n}`, type: 'message', role: 'assistant', model: body.model, content: [], stop_reason: null, stop_sequence: null, usage: { input_tokens: 12, output_tokens: 1 } }
  })
  let i = 0
  for (const block of plan.blocks) {
    if (block.type === 'text') {
      sse(res, 'content_block_start', { index: i, content_block: { type: 'text', text: '' } })
      for (const piece of block.pieces) {
        if (res.destroyed) return
        res.write(`event: content_block_delta\ndata: {"type":"content_block_delta","index":${i},"delta":{"type":"text_delta","text":${piece}}}\n\n`)
        await sleep(block.gap ?? 10)
      }
      sse(res, 'content_block_stop', { index: i })
    } else {
      sse(res, 'content_block_start', { index: i, content_block: { type: 'tool_use', id: `toolu_${n}_${i}`, name: block.name, input: {} } })
      sse(res, 'content_block_delta', { index: i, delta: { type: 'input_json_delta', partial_json: JSON.stringify(block.input) } })
      sse(res, 'content_block_stop', { index: i })
    }
    i++
  }
  sse(res, 'message_delta', { delta: { stop_reason: plan.stop, stop_sequence: null }, usage: { output_tokens: 9 } })
  sse(res, 'message_stop', {})
  res.end()
}

const say = (...pieces) => ({ stop: 'end_turn', blocks: [{ type: 'text', pieces: pieces.map((p) => JSON.stringify(p)) }] })
const call = (name, input) => ({ stop: 'tool_use', blocks: [{ type: 'tool_use', name, input }] })

function plan(body) {
  const prompt = firstUserText(body.messages)
  const result = lastToolResult(body.messages)
  if (result) {
    const content = typeof result.content === 'string' ? result.content : (result.content ?? []).map((c) => c.text ?? '').join('')
    if (prompt.includes('SCHEMA')) return say('Done.')
    return say(`tool ${result.is_error ? 'error' : 'ok'}: `, content.replace(/\s+/g, ' ').slice(0, 400))
  }
  let m
  if ((m = /READ:(\S+)/.exec(prompt))) return call('Read', { file_path: m[1] })
  if ((m = /GLOB:([^@\s]+)(?:@(\S+))?/.exec(prompt))) return call('Glob', m[2] ? { pattern: m[1], path: m[2] } : { pattern: m[1] })
  if ((m = /GREP:([^@\s]+)@(\S+)/.exec(prompt))) return call('Grep', { pattern: m[1], path: m[2], output_mode: 'content' })
  if ((m = /FETCH:(\S+)/.exec(prompt))) return call('WebFetch', { url: m[1], prompt: 'summarise' })
  if ((m = /SEARCH:(\S+)/.exec(prompt))) return call('WebSearch', { query: m[1] })
  if ((m = /TOOL:(\S+)/.exec(prompt))) return call(m[1], {})
  if (prompt.includes('SCHEMA')) return call('StructuredOutput', { answer: 'forty-two', n: 42 })
  if (prompt.includes('EMOJI')) return { stop: 'end_turn', blocks: [{ type: 'text', pieces: ['"ab\\ud83d"', '"\\ude00cd"'] }] }
  if (prompt.includes('HANG')) return { stop: 'end_turn', blocks: [{ type: 'text', gap: 150, pieces: Array.from({ length: 400 }, (_, k) => JSON.stringify(`w${k} `)) }] }
  return say('Hello ', 'from ', 'the ', 'stand-in.')
}

const server = http.createServer((req, res) => {
  let raw = ''
  req.on('data', (c) => (raw += c))
  req.on('end', async () => {
    let body = {}
    try {
      body = raw ? JSON.parse(raw) : {}
    } catch {}
    const tools = (body.tools ?? []).map((t) =>
      t.allowed_domains || t.blocked_domains ? { name: t.name, type: t.type, allowed_domains: t.allowed_domains ?? null, blocked_domains: t.blocked_domains ?? null } : t.name
    )
    log({
      method: req.method,
      path: req.url.split('?')[0],
      key: req.headers['x-api-key'] ?? null,
      auth: req.headers.authorization ? 'present' : null,
      model: body.model,
      stream: !!body.stream,
      tools,
      system: systemText(body.system),
      prompt: firstUserText(body.messages).slice(0, 200),
      messages: (body.messages ?? []).length,
      planted: [...new Set(raw.match(/PLANTED-[A-Z-]+MARKER/g) ?? [])]
    })
    const path = req.url.split('?')[0]
    if (req.method === 'POST' && path === '/v1/messages') {
      if (firstUserText(body.messages).includes('AUTH401')) {
        res.writeHead(401, { 'content-type': 'application/json' })
        res.end(JSON.stringify({ type: 'error', error: { type: 'authentication_error', message: 'invalid x-api-key' } }))
        return
      }
      const p = plan(body)
      if (body.stream) return stream(res, body, p)
      const text = p.blocks[0]?.type === 'text' ? p.blocks[0].pieces.map((x) => JSON.parse(x)).join('') : 'ok'
      res.writeHead(200, { 'content-type': 'application/json' })
      res.end(
        JSON.stringify({
          id: `msg_${++n}`,
          type: 'message',
          role: 'assistant',
          model: body.model,
          content: [{ type: 'text', text }],
          stop_reason: 'end_turn',
          stop_sequence: null,
          usage: { input_tokens: 5, output_tokens: 1 }
        })
      )
      return
    }
    if (req.method === 'POST' && path === '/v1/messages/count_tokens') {
      res.writeHead(200, { 'content-type': 'application/json' })
      res.end('{"input_tokens":12}')
      return
    }
    if (req.method === 'GET' && path === '/v1/models') {
      res.writeHead(200, { 'content-type': 'application/json' })
      res.end(
        JSON.stringify({
          data: [{ type: 'model', id: 'claude-standin-1', display_name: 'Stand-in 1', created_at: '2026-01-01T00:00:00Z' }],
          has_more: false,
          first_id: 'claude-standin-1',
          last_id: 'claude-standin-1'
        })
      )
      return
    }
    res.writeHead(404, { 'content-type': 'application/json' })
    res.end('{"type":"error","error":{"type":"not_found_error","message":"stand-in"}}')
  })
})
server.listen(0, '127.0.0.1', () => fs.writeFileSync(portFile, String(server.address().port)))
process.on('SIGTERM', () => process.exit(0))
