// Writes packages/agents/unicode.blood: the Unicode tables the Demo answers need, from this Node's
// own Unicode data, so a Demo answer treats a character the way Electron's regular expressions
// and normalize() do. From blood/:
//   node packages/agents/testdata/unicode-tables.mjs          rewrites unicode.blood
//   node packages/agents/testdata/unicode-tables.mjs --check  fails when unicode.blood differs
// Not run in CI: another Node version carries other Unicode data, and the header names it.
import fs from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const target = path.join(path.dirname(fileURLToPath(import.meta.url)), '..', 'unicode.blood')
const check = process.argv.includes('--check')
const re = /[\p{L}\p{N}]/u
const ranges = []
let start = -1
for (let c = 0; c <= 0x110000; c++) {
  const ok = c <= 0x10ffff && !(c >= 0xd800 && c <= 0xdfff) && re.test(String.fromCodePoint(c))
  if (ok && start < 0) start = c
  if (!ok && start >= 0) {
    ranges.push(start, c - 1)
    start = -1
  }
}
const slug = []
for (let c = 0x80; c <= 0x10ffff; c++) {
  if (c >= 0xd800 && c <= 0xdfff) continue
  const s = String.fromCodePoint(c)
    .toLowerCase()
    .normalize('NFKD')
    .replace(/[\u0300-\u036f]/g, '')
  if (s === '' || /[a-z0-9]/.test(s)) slug.push(c.toString(16) + '=' + s.replace(/[^a-z0-9]+/g, '-'))
}
const rows = []
for (let i = 0; i < ranges.length; i += 8)
  rows.push(
    '    ' +
      ranges
        .slice(i, i + 8)
        .map((x) => '0x' + x.toString(16))
        .join(', ') +
      ','
  )
const out = `/// Unicode tables for the Demo answers, made from Node ${process.versions.node}'s Unicode ${process.versions.unicode} data by
/// packages/agents/testdata/unicode-tables.mjs; from blood/, \`node packages/agents/testdata/unicode-tables.mjs\`
/// remakes this file and \`--check\` compares it.
namespace agents

/// The ranges, first and last, of the characters JavaScript's \`/[\\p{L}\\p{N}]/u\` matches.
priv const LETTERS_AND_NUMBERS: [u32; ${ranges.length}] = [
${rows.join('\n')}
]

/// Whether \`c\` is a letter or a number (\`/[\\p{L}\\p{N}]/u\`).
pub fn is_letter_or_number(c: u32) -> bool {
    let lo: u64 = 0
    let hi: u64 = ${ranges.length / 2}
    while lo < hi {
        let mid = (lo + hi) / 2
        if c < LETTERS_AND_NUMBERS[mid * 2] {
            hi = mid
        } else if c > LETTERS_AND_NUMBERS[mid * 2 + 1] {
            lo = mid + 1
        } else {
            return true
        }
    }
    false
}

/// Characters past ASCII that \`slugify\` does not turn into a dash: each, in hex, with what
/// \`toLowerCase().normalize('NFKD')\` leaves of it once combining accents are dropped and
/// everything but \`a-z0-9\` is a dash.
priv const SLUG_CHARS: str = r"
${slug.join('\n')}
"

/// What \`slugify\` makes of the character \`c\`, past ASCII.
pub fn slug_char(c: u32) -> str {
    let key = "\\n\${std.text.fmt_hex_u64(c.to_u64(), 0)}="
    let .Ok(at) = try { SLUG_CHARS.find(key)? } else { return "-" }
    let from = at + key.len()
    let end = SLUG_CHARS.find_from("\\n", from) ?? SLUG_CHARS.len()
    SLUG_CHARS[from..end].clone()
}
`
if (check) {
  const same = fs.readFileSync(target, 'utf8') === out
  console.log(
    same
      ? `unicode.blood matches Node ${process.versions.node}'s Unicode ${process.versions.unicode} data`
      : `unicode.blood differs from what Node ${process.versions.node}'s Unicode ${process.versions.unicode} data makes`
  )
  process.exit(same ? 0 : 1)
}
fs.writeFileSync(target, out)
console.log(`wrote ${target}: ${ranges.length / 2} letter and number ranges, ${slug.length} slug characters`)
