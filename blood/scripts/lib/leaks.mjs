// Where a secret typed into the test host could end up outside the field it was typed into. Each
// helper answers the places that hold the marker, so a test can name them when one does.
import { spawnSync } from 'node:child_process'
import fs from 'node:fs'
import path from 'node:path'
import { STRAY_PREFS } from './testhost.mjs'

// The marker as the bytes a file could hold it in: UTF-8, UTF-16 either way, and base64.
function forms(marker) {
  return [Buffer.from(marker, 'utf8'), Buffer.from(marker, 'utf16le'), Buffer.from(Buffer.from(marker, 'utf16le').swap16()), Buffer.from(Buffer.from(marker).toString('base64'))]
}

// Every file under dir, and the test host's stray defaults file, that holds the marker in any
// form; also how many files were read.
export function filesHolding(dir, marker) {
  const want = forms(marker)
  const hits = []
  let read = 0
  const look = (file) => {
    let buf
    try {
      buf = fs.readFileSync(file)
    } catch {
      return
    }
    read++
    if (want.some((w) => buf.includes(w))) hits.push(file)
  }
  const walk = (d) => {
    let entries
    try {
      entries = fs.readdirSync(d, { withFileTypes: true })
    } catch {
      return
    }
    for (const e of entries) {
      const p = path.join(d, e.name)
      if (e.isDirectory()) walk(p)
      else if (e.isFile()) look(p)
    }
  }
  walk(dir)
  if (fs.existsSync(STRAY_PREFS)) look(STRAY_PREFS)
  return { hits, read }
}

// What the system log kept from process pid in the last few minutes, as text; it holds NSLog
// and os_log lines, which never reach the test host's stderr.
export function systemLog(pid, minutes = 5) {
  const r = spawnSync('/usr/bin/log', ['show', '--style', 'compact', '--info', '--debug', '--last', minutes + 'm', '--predicate', 'processID == ' + Number(pid)], {
    encoding: 'utf8',
    timeout: 60000,
    maxBuffer: 64 << 20
  })
  return { ok: r.status === 0, text: (r.stdout || '') + (r.stderr || '') }
}

export const holds = (text, marker) => typeof text === 'string' && text.includes(marker)

// How many objects of each class in `classes` are alive in process pid, read by macOS's heap tool;
// ok is false, with why, when heap could not read the process.
export function liveObjects(pid, classes) {
  const r = spawnSync('heap', [String(pid)], { encoding: 'utf8', maxBuffer: 1 << 28 })
  const counts = Object.fromEntries(classes.map((c) => [c, 0]))
  if (r.status !== 0) return { ok: false, why: (r.stderr || r.error?.message || '').trim(), counts }
  for (const line of r.stdout.split('\n')) {
    const m = /^\s*(\d+)\s+\d+\s+[\d.]+\s+(\S+)\s+(ObjC|CFType)\b/.exec(line)
    if (m && m[2] in counts) counts[m[2]] += Number(m[1])
  }
  return { ok: true, counts }
}
