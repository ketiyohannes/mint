// slugify on more than the unit tests give it: every code point of the 256-code-point blocks where
// some code point keeps a letter or digit, each between two a's so each one's part shows; strings
// mixing scripts; and cuts that land on a dash.

// Blocks holding every code point above ASCII whose slug is not a single dash (in Unicode 17).
const BLOCKS = [
  0x0000, 0x0100, 0x0200, 0x0300, 0x0400, 0x1d00, 0x1e00, 0x1f00, 0x2000, 0x2100, 0x2200, 0x2400, 0x2a00, 0x2c00, 0x3200, 0x3300, 0xfb00, 0xfe00, 0xff00, 0x10500, 0x10700, 0x1cc00, 0x1d400, 0x1d500,
  0x1d600, 0x1d700, 0x1f100, 0x1fb00
]

const block = (start) => {
  let s = 'a'
  for (let cp = start; cp < start + 256; cp++) s += String.fromCodePoint(cp) + 'a'
  return [s, 1_000_000]
}

const PIECES = [
  'Linear',
  'ALGEBRA',
  'Ü',
  'ß',
  'Æ',
  'ø',
  'İ',
  'Σ',
  'ς',
  'Ǆ',
  'ﬁ',
  '½',
  '①',
  '㎉',
  'ℌ',
  'K',
  'Å',
  'ｗ',
  '٣',
  '日本',
  'Ελληνικά',
  'Русский',
  'हिन्दी',
  'العربية',
  'עברית',
  'Tiếng Việt',
  '한국어',
  '🙂',
  '👩‍👩‍👧',
  'e\u0301',
  'a\u20dd',
  '\u0345',
  '\u00ad',
  '\u200b',
  '\ufeff',
  ' ',
  '  ',
  '\t',
  '\n',
  '-',
  '--',
  '_',
  ':',
  '.',
  "'",
  '(',
  ')',
  '0',
  '9',
  'z',
  'Z',
  '\u2028',
  '\u3000',
  '™',
  '℡',
  'Ⅻ',
  'ǅ',
  'ŉ',
  'ĳ'
]

// A fixed linear congruential sequence, so every run writes the same inputs.
let state = 7
const next = () => {
  state = (state * 1103515245 + 12345) % 2147483648
  return state
}
const mixed = new Map()
while (mixed.size < 60) {
  let s = ''
  const n = 1 + (next() % 9)
  for (let j = 0; j < n; j++) s += PIECES[next() % PIECES.length]
  const max = [48, 40, 24, 10, 3][next() % 5]
  mixed.set(s + '\u0000' + max, [s, max])
}

export default {
  slugify: [
    ['Linear Algebra: Part 1'],
    ['a long title', 10],
    ['Linear Algebra: Part 1', 7],
    ['Linear Algebra: Part 1', 6],
    ['Linear Algebra: Part 1', 0],
    ['Linear Algebra: Part 1', 1],
    ['---Linear---Algebra---', 9],
    ['  ?!  '],
    [''],
    ['Ærøskøbing Straße Œuvre'],
    ['İstanbul ΣΑΣ σας'],
    ['ǅemal ĳs ŉ ﬁne ½ ① ㎉ ℌ K Å'],
    ['日本語の本'],
    ['Crème brûlée, à la carte'],
    ['e\u0301e\u0300 a\u0345b a\u20ddb'],
    ['x'.repeat(60)],
    ['x'.repeat(47) + ' y'],
    ['x'.repeat(48) + ' y'],
    ['Ⅻ Ⅳ ⅻ'],
    ['A\u00adB\u200bC'],
    ...BLOCKS.map(block),
    ...mixed.values()
  ]
}
