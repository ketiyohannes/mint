import { QUICK_MAX_MINUTES, QUICK_MIN_MINUTES } from '@shared/mode'
import type { QuickCourse, QuickSection } from '@shared/types'

/** The plan as the model wrote it (already schema-validated). */
export interface RawQuickPlan {
  title: string
  summary: string
  minutes: number
  sections: { title: string; covers: string; minutes: number }[]
}

const MAX_SECTIONS = 14
/** One part is one model turn: longer than this and the turn gets unreliable. */
const MAX_SECTION_MINUTES = 25
/** A part's text, at most (far beyond what its reading time needs). */
const MAX_BODY = 80_000
/** Total characters of already-written parts included as context for the next part. */
const MAX_PRIOR_CONTEXT = 24_000

/**
 * Raw XML tool-call markup emitted as plain text when a model tries to call a
 * tool on a turn with no tools (for example `<invoke name="Read"><parameter ...>`).
 */
const TOOL_CALL_MARKUP = /<(?:antml:)?(?:function_calls|tool_call)\b[^>]*>|<(?:antml:)?invoke\b[^>]*\bname\s*=\s*["'][^"']+["'][^>]*>[\s\S]*?(?:<(?:antml:)?parameter\b|<\/(?:antml:)?invoke>)/i

/** Strip fenced code blocks and inline code spans so checks only inspect prose. */
function stripCode(markdown: string): string {
  const out: string[] = []
  let fence: { char: string; len: number } | null = null
  for (const line of markdown.split('\n')) {
    const trimmed = line.trimStart()
    if (!fence) {
      const open = /^(`{3,})[^`]*$/.exec(trimmed) ?? /^(~{3,})/.exec(trimmed)
      if (open) {
        fence = { char: open[1][0], len: open[1].length }
        continue
      }
      out.push(line.replace(/(`+)[^\n]*?\1/g, ''))
    } else if (new RegExp(`^${fence.char}{${fence.len},}\\s*$`).test(trimmed)) {
      fence = null
    }
  }
  return out.join('\n')
}

/** True when text contains raw XML tool-call markup outside code blocks. */
export function hasToolCallMarkup(text: string): boolean {
  if (!text.includes('<')) return false
  return TOOL_CALL_MARKUP.test(stripCode(text))
}

/** Keep the opening and ending of a long part within `limit` characters. */
function clipEnds(text: string, limit: number, headRatio: number): string {
  if (text.length <= limit) return text
  const marker = '\n\n[…]\n\n'
  if (limit <= marker.length + 40) return text.slice(-Math.max(0, limit))
  const avail = limit - marker.length
  const headLen = Math.floor(avail * headRatio)
  const tailLen = avail - headLen
  const rawHead = headLen > 0 ? text.slice(0, headLen) : ''
  const head = rawHead ? rawHead.replace(/\s+\S*$/, '') || rawHead : ''
  const rawTail = text.slice(-tailLen)
  const tail = rawTail.replace(/^\S+\s+/, '') || rawTail
  return head ? `${head}${marker}${tail}` : `…${tail}`
}

/**
 * Bounded excerpt of the parts already written before `index`, so the writer
 * keeps the same terms, code and examples without needing to read COURSE.md.
 */
export function earlierPartsContext(sections: QuickSection[], index: number, maxChars = MAX_PRIOR_CONTEXT): string {
  const written = sections
    .slice(0, index)
    .map((s, i) => ({ num: i + 1, title: s.title, body: s.body?.trim() ?? '' }))
    .filter((s) => s.body && !hasToolCallMarkup(s.body))
  if (!written.length) return ''

  const format = (num: number, title: string, body: string) => `### Part ${num}: ${title}\n\n${body}`
  const full = written.map((s) => format(s.num, s.title, s.body)).join('\n\n')
  if (full.length <= maxChars) return full

  const prev = written[written.length - 1]
  const older = written.slice(0, -1)
  const overhead = written.reduce((n, s) => n + format(s.num, s.title, '').length, 0) + (written.length - 1) * 2
  const bodyBudget = Math.max(0, maxChars - overhead)
  if (bodyBudget === 0) return ''

  if (!older.length) {
    return format(prev.num, prev.title, clipEnds(prev.body, bodyBudget, 0.25))
  }

  // Keep as much of the immediately preceding part as possible so the transition stays seamless.
  const olderRaw = older.reduce((n, s) => n + s.body.length, 0)
  const prevBudget = Math.min(prev.body.length, Math.max(Math.floor(bodyBudget * 0.45), bodyBudget - olderRaw))
  const olderBudget = Math.max(0, bodyBudget - prevBudget)
  const perOlder = Math.floor(olderBudget / older.length)

  const parts = older.map((s) => format(s.num, s.title, s.body.length <= perOlder ? s.body : clipEnds(s.body, perOlder, 0.6)))
  parts.push(format(prev.num, prev.title, prev.body.length <= prevBudget ? prev.body : clipEnds(prev.body, prevBudget, 0.2)))
  return parts.join('\n\n')
}

const oneLine = (s: string, max: number) =>
  String(s ?? '')
    .replace(/\s+/g, ' ')
    .trim()
    .slice(0, max)

const clamp = (n: number, lo: number, hi: number) => Math.min(hi, Math.max(lo, n))

/** The reading time a learner asked for, as a whole number of minutes in range; null when they left it open. */
export function cleanMinutes(value: unknown): number | null {
  const n = Number(value)
  return Number.isFinite(n) && n > 0 ? Math.round(clamp(n, QUICK_MIN_MINUTES, QUICK_MAX_MINUTES)) : null
}

/**
 * Turn a model-written plan into a course to write. Code guarantees:
 *  - a title, and at least one part with a title
 *  - a bounded number of parts, each short enough to write in one turn
 *  - the course's reading time is the sum of its parts, and close to what the
 *    learner asked for when they named a length
 */
export function validateQuickPlan(raw: RawQuickPlan, request: string, asked: number | null): QuickCourse | null {
  const parts = raw.sections
    .map((s) => ({ title: oneLine(s.title, 120), covers: oneLine(s.covers, 800), minutes: Number.isFinite(s.minutes) && s.minutes > 0 ? s.minutes : 5 }))
    .filter((s) => s.title)
    .slice(0, MAX_SECTIONS)
  if (!parts.length) return null

  // The whole is what was asked for, else what the model chose, else what its parts add up to.
  const planned = parts.reduce((sum, s) => sum + s.minutes, 0)
  const total = clamp(asked ?? (Number.isFinite(raw.minutes) && raw.minutes > 0 ? raw.minutes : planned), QUICK_MIN_MINUTES, Math.min(QUICK_MAX_MINUTES, parts.length * MAX_SECTION_MINUTES))
  const scale = total / planned
  const sections: QuickSection[] = parts.map((s, i) => ({ id: `p${i + 1}`, title: s.title, covers: s.covers, minutes: Math.round(clamp(s.minutes * scale, 1, MAX_SECTION_MINUTES)) }))
  // Rounding each part can leave the whole a minute or two off: the longest part takes the difference.
  const longest = sections.reduce((a, b) => (b.minutes > a.minutes ? b : a))
  longest.minutes = clamp(longest.minutes + Math.round(total) - sections.reduce((sum, s) => sum + s.minutes, 0), 1, MAX_SECTION_MINUTES)

  const now = new Date().toISOString()
  return {
    title: oneLine(raw.title, 100) || oneLine(request, 60) || 'Quick course',
    summary: oneLine(raw.summary, 500),
    request: request.trim().slice(0, 4000),
    minutes: sections.reduce((sum, s) => sum + s.minutes, 0),
    sections,
    status: 'writing',
    createdAt: now,
    updatedAt: now
  }
}

/**
 * A written part as it is stored: mint shows the part's title itself, so a
 * heading the model opened with is dropped, and the text is bounded.
 */
export function cleanSectionBody(text: string): string {
  return text
    .trim()
    .replace(/^#{1,6} [^\n]*\n+/, '')
    .slice(0, MAX_BODY)
    .trim()
}
