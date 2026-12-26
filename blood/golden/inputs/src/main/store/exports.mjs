// The /teach exports on fixed inputs, since the app writes them from a 400 ms timer and which
// states the unit tests happen to export depends on timing. Two kinds:
// - Electron's own class folders in blood/packages/model/testdata/electron, each given to every
//   function the way writeExportsUnlocked gives it, so the store's tests can look up the whole
//   set of files a folder should get.
// - Made-up records reaching every branch: empty lists, a source that is gone, a superseded
//   record that is not there, titles with punctuation or no Latin letters, a multi-line request,
//   reading times either side of each rounding, and glossary terms ordered by localeCompare.
// Records and notes come as whole lists: every record of a list gets recordFileName and
//   recordMd with that list, every note noteFileName and noteMd, so a list can be written as a
//   folder and every file in it looked up.
import fs from 'node:fs'
import path from 'node:path'
import { REPO } from '../../../../serialize.mjs'

const T0 = '2026-01-05T09:00:00.000Z'
const out = {
  missionMd: [],
  curriculumMd: [],
  contentsMd: [],
  quickCourseMd: [],
  resourcesMd: [],
  glossaryMd: [],
  recordFileName: [],
  recordMd: [],
  noteFileName: [],
  noteMd: []
}
const seen = new Set()
const push = (fn, args) => {
  const key = fn + JSON.stringify(args)
  if (seen.has(key)) return
  seen.add(key)
  out[fn].push(args)
}
const records = (list) => list.forEach((r) => (push('recordFileName', [r]), push('recordMd', [r, list])))
const notes = (list) => list.forEach((n) => (push('noteFileName', [n]), push('noteMd', [n])))

// Electron's folders, as writeExportsUnlocked reads them: a missing state file is its default.
const ELECTRON = path.join(REPO, 'blood/packages/model/testdata/electron')
for (const name of fs.readdirSync(ELECTRON).sort()) {
  const dir = path.join(ELECTRON, name)
  if (!fs.statSync(dir).isDirectory()) continue
  const read = (file, fallback) => {
    const p = path.join(dir, 'state', file + '.json')
    return fs.existsSync(p) ? JSON.parse(fs.readFileSync(p, 'utf8')) : fallback
  }
  const meta = JSON.parse(fs.readFileSync(path.join(dir, 'class.json'), 'utf8'))
  const sources = read('sources', [])
  const curriculum = read('curriculum', null)
  const contents = read('contents', null)
  const quick = read('quickCourse', null)
  push('missionMd', [meta])
  push('resourcesMd', [meta, sources, read('proposals', [])])
  push('glossaryMd', [meta, read('glossary', [])])
  if (curriculum) push('curriculumMd', [curriculum, sources])
  if (contents) push('contentsMd', [meta, contents, sources])
  if (quick) push('quickCourseMd', [quick])
  records(read('records', []))
  notes(read('notes', []))
}

const intake = (o = {}) => ({ timeline: '', timePerWeek: '', sessionLength: '', priorExperience: '', preferences: '', materialsMode: 'own', ...o })
const mission = (o = {}) => ({ topic: '', why: '', successLooksLike: [], constraints: [], outOfScope: [], ...o })
const meta = (o = {}) => ({
  id: 'class_fixture',
  title: 'Fixture',
  createdAt: T0,
  updatedAt: T0,
  stage: 'active',
  mode: 'course',
  mission: mission(),
  intake: intake(),
  trustedDomains: [],
  hue: 200,
  ...o
})
const odd = 'C++ & Ελληνικά: «why?» / 日本'

push('missionMd', [meta()])
push('missionMd', [
  meta({
    title: odd,
    mission: mission({
      topic: 'Topology',
      why: 'Read proofs\nwith confidence',
      successLooksLike: ['Prove Urysohn', '', 'Teach it'],
      constraints: ['', 'No paid books', 'Evenings'],
      outOfScope: ['proofs', '']
    }),
    intake: intake({ timePerWeek: '3 hours', timeline: '' })
  })
])
push('missionMd', [meta({ title: odd, mission: mission({ why: ' ' }), intake: intake({ timeline: 'By June\nor July' }) })])
push('missionMd', [meta({ title: '', mission: mission({ constraints: ['Only one'] }), intake: intake({ timePerWeek: '2 h', timeline: 'A month' }) })])

const source = (id, title, o = {}) => ({ id, classId: 'class_fixture', kind: 'pdf', title, origin: 'user', addedAt: T0, wordCount: 10, sectionCount: 1, ...o })
const sources = [
  source('src_a', 'Notes on [sets]', { kind: 'markdown' }),
  source('src_b', 'Munkres', { kind: 'web', url: 'https://example.org/munkres', domain: 'example.org' }),
  source('src_c', 'Blank url', { kind: 'web', url: '', why: '' }),
  source('src_d', 'Lecture', { kind: 'youtube', origin: 'trusted', url: 'https://www.youtube.com/watch?v=x', why: 'Short and clear.\nWith pictures.' }),
  source('src_e', '', { kind: 'text', origin: 'trusted' })
]
const proposal = (id, title, status, domain = 'mit.edu') => ({ id, title, url: 'https://' + domain + '/x', domain, kind: 'web', why: 'Why', covers: 'All', newDomain: false, status })
push('resourcesMd', [meta(), [], []])
push('resourcesMd', [
  meta({ title: odd, trustedDomains: ['mit.edu', 'youtube.com', 'en.wikipedia.org'] }),
  sources,
  [proposal('prop_1', 'Rejected one', 'rejected'), proposal('prop_2', 'Kept', 'proposed'), proposal('prop_3', 'Also rejected', 'rejected', 'example.com'), proposal('prop_4', 'Done', 'imported')]
])
push('resourcesMd', [meta({ trustedDomains: ['mit.edu'] }), sources.slice(1, 2), [proposal('prop_2', 'Kept', 'approved'), proposal('prop_5', 'Failed', 'failed')]])
push('resourcesMd', [meta({ trustedDomains: [] }), [], [proposal('prop_6', '', 'rejected', '')]])

const ref = (sourceId, section) => ({ sourceId, section })
const topic = (id, o = {}) => ({ id, title: 'Topic ' + id, objective: 'Learn ' + id, prerequisites: [], sources: [], practice: '', gate: '', ...o })
push('curriculumMd', [{ version: 1, updatedAt: T0, summary: '', project: null, assumptions: [], cadence: '', milestones: [] }, []])
push('curriculumMd', [
  {
    version: 12,
    updatedAt: T0,
    summary: 'A plan in\ntwo lines.',
    project: { title: 'A proof', deliverable: 'Written up' },
    assumptions: ['You know sets', ''],
    cadence: 'Two lessons a week',
    milestones: [
      {
        id: 'm1',
        title: 'Spaces',
        deliverable: 'A list of examples',
        topics: [
          topic('t1', { sources: [ref('src_b', 'p. 12'), ref('src_gone', 'Chapter 2'), ref('src_e', '')], practice: 'Exercises 1-4', gate: 'Explain an open set' }),
          topic('t2', { prerequisites: ['t1', 't0'], practice: '', gate: 'Pass' }),
          topic('t3', { title: odd, objective: '' })
        ]
      },
      { id: 'm2', title: '', deliverable: '', topics: [] }
    ],
    removed: ['Old lesson']
  },
  sources
])
push('curriculumMd', [
  {
    version: 3,
    updatedAt: T0,
    summary: 'Short.',
    project: { title: '', deliverable: '' },
    assumptions: [],
    cadence: '',
    milestones: [{ id: 'm1', title: 'Only', deliverable: 'x', topics: [topic('t1')] }]
  },
  []
])

const item = (id, title, summary, refs = []) => ({ id, title, summary, sources: refs })
push('contentsMd', [meta(), { updatedAt: T0, summary: '', items: [] }, []])
push('contentsMd', [
  meta({ title: odd }),
  {
    updatedAt: T0,
    summary: 'What the paper\ncontains.',
    items: [item('i1', 'Attention', 'Weights\nover tokens', [ref('src_b', 'p. 2'), ref('src_gone', 'Results')]), item('i2', '', ''), item('i3', 'Ελληνικά', 'Greek', [ref('src_e', 'Intro')])]
  },
  sources
])

const part = (id, minutes, body) => ({ id, title: 'Part ' + id, covers: 'Covers ' + id, minutes, ...(body === undefined ? {} : { body }) })
const course = (minutes, sections, request = 'Teach me sets') => ({ title: 'Sets', summary: 'A short read.', request, minutes, sections, status: 'ready', createdAt: T0, updatedAt: T0 })
for (const m of [0, 0.49, 0.5, 1, 1.5, 59.49, 59.5, 60, 60.4, 61, 119.5, 120, 121, 600, 1439.5, -5, 1e6, 123456789.4]) push('quickCourseMd', [course(m, [part('p1', 5, 'Body one.')])])
push('quickCourseMd', [course(20, [], 'A\n\nrequest\twith\u00a0every\u2028kind\u3000of\ufeffspace\u200band\u180ea zero-width one')])
push('quickCourseMd', [{ ...course(30, [part('p1', 10, 'Written\n\nin two paragraphs.'), part('p2', 10), part('p3', 10, '')], '  Padded  '), title: odd, summary: '', status: 'writing' }])

const term = (id, t, o = {}) => ({ id, term: t, definition: 'Means ' + t, avoid: [], addedAt: T0, updatedAt: T0, ...o })
const terms = (list) => list.map((t, i) => term('term_' + i, t))
push('glossaryMd', [meta(), []])
push('glossaryMd', [
  meta({ title: odd }),
  [
    term('term_1', 'Same', { definition: 'First of two\nequal terms.' }),
    term('term_2', 'Basis', { avoid: ['span', 'base'] }),
    term('term_3', 'Same', { definition: 'Second of two.', avoid: [''] }),
    term('term_4', '', { definition: '' })
  ]
])
push('glossaryMd', [
  meta(),
  terms(['apple', 'Apple', 'APPLE', 'apples', 'résumé', 'Résumé', 'resume', 'resumé', 'Resume', 'role', 'rôle', 'Rolle', 'cote', 'côte', 'coté', 'côté', 'naïve', 'naive', 'Naive'])
])
push('glossaryMd', [meta(), terms(['a b', 'ab', 'a-b', 'a_b', 'a.b', "a'b", 'a’b', 'a–b', 'a—b', 'a/b', 'a(b)', 'a, b', 'a: b', '"a"', '“a”', 'a\u00a0b', ' a', 'a ', 'a  b'])])
push('glossaryMd', [meta(), terms(['10', '9', '2-norm', 'L1', 'l1', 'L2', 'l10', '1st', '1.5', '0', '007', 'x2', 'x10', 'A1', 'a1', '½'])])
push('glossaryMd', [
  meta(),
  terms([
    'Gödel',
    'Godel',
    'Erdős',
    'Erdos',
    'Łukasiewicz',
    'Lukasiewicz',
    'Straße',
    'Strasse',
    'strasse',
    'Æther',
    'aether',
    'Ørsted',
    'Orsted',
    'œuvre',
    'oeuvre',
    'Þorn',
    'thorn',
    'Ðe',
    'De',
    'đe',
    'İstanbul',
    'Istanbul',
    'ıi',
    'Nguyễn',
    'Nguyen',
    'Việt',
    'Viet',
    'ﬁne',
    'fine',
    'Ĳssel',
    'IJssel'
  ])
])
// Outside Latin, mint orders by code point after lowercasing; these agree with Node.
push('glossaryMd', [meta(), terms(['λ', 'Λ', 'α', 'Ω', 'ω', 'β', 'a', 'z', 'б', 'а', 'Я', 'я', '日本', '中'])])

// Random terms, from a fixed sequence so every run gives the same inputs: Latin words a learner
// would write, then every character of the supported ranges mixed with combining marks.
let state = 20260105
const next = (n) => {
  state = (state * 1103515245 + 12345) % 2147483648
  return state % n
}
const WORDY = [
  ..."abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789   -'.,()/:",
  'é',
  'è',
  'ê',
  'ë',
  'à',
  'â',
  'ä',
  'á',
  'ç',
  'ñ',
  'ö',
  'ü',
  'ó',
  'í',
  'ú',
  'ø',
  'å',
  'æ',
  'œ',
  'ß',
  'ł',
  'É',
  'Ö',
  'Ü',
  'Å',
  'Ø',
  '’',
  '–',
  '—',
  '“',
  '”',
  '\u00a0',
  'ı',
  'İ',
  'ð',
  'þ',
  'ğ',
  'ş',
  'č',
  'ř',
  'ž',
  'ő',
  'ű'
]
// The characters store's collation table covers: ASCII, Latin-1 to Spacing Modifier Letters,
// Latin Extended Additional, General Punctuation, the euro sign and the Latin ligatures, less
// the few ICU orders as two letters it has no single place for (ŀ Ŀ ʧ ʨ ʩ).
const LEFT_OUT = [0x13f, 0x140, 0x2a7, 0x2a8, 0x2a9]
const SUPPORTED = []
for (const [lo, hi] of [
  [0x20, 0x7e],
  [0xa0, 0x2ff],
  [0x1e00, 0x1eff],
  [0x2010, 0x205e],
  [0x20ac, 0x20ac],
  [0xfb00, 0xfb06]
])
  for (let cp = lo; cp <= hi; cp++) if (!/\p{Cn}|\p{Cs}/u.test(String.fromCodePoint(cp)) && !LEFT_OUT.includes(cp)) SUPPORTED.push(String.fromCodePoint(cp))
const MARKS = Array.from({ length: 0x63 }, (_, i) => String.fromCodePoint(0x300 + i))
const word = (pool, marks) => {
  let s = pool[next(pool.length)]
  const n = next(10)
  for (let i = 0; i < n; i++) s += marks && next(6) === 0 ? MARKS[next(MARKS.length)] : pool[next(pool.length)]
  return s
}
for (let k = 0; k < 3; k++) push('glossaryMd', [meta(), terms(Array.from({ length: 150 }, () => word(WORDY, false)))])
for (let k = 0; k < 2; k++) push('glossaryMd', [meta(), terms(Array.from({ length: 150 }, () => word(SUPPORTED, true)))])
push('glossaryMd', [meta(), terms(SUPPORTED)])

const record = (id, number, slug, o = {}) => ({ id, number, slug, title: 'Record ' + number, body: 'What was shown.', evidence: '', kind: 'understanding', createdAt: T0, ...o })
records([
  record('lr_1', 1, 'sets-are-collections', { evidence: 'Said "a set is a collection"\nand gave two examples.', supersededBy: 'lr_2' }),
  record('lr_2', 2, 'sets-are-defined-by-members', { title: odd, body: 'Two\nlines.' }),
  record('lr_3', 7, 'gone-superseder', { supersededBy: 'lr_gone', kind: 'misconception' }),
  record('lr_4', 12345, 'big-number', { evidence: '' }),
  record('lr_5', 0, '', { title: '', body: '' }),
  record('lr_6', 3, 'kept/in-a-folder', { kind: 'prior-knowledge' })
])
const note = (id, title, o = {}) => ({ id, classId: 'class_fixture', kind: 'note', title, body: 'Body of ' + title, authoredBy: 'learner', createdAt: T0, updatedAt: T0, ...o })
notes([
  note('note_000000abcdef', 'My summary', { format: 'html', body: '<p>Eigen <b>values</b></p>' }),
  note('note_111111fedcba', odd, { kind: 'reference', authoredBy: 'tutor-draft' }),
  note('n1', 'Ελληνικά'),
  note('note_2', ''),
  note('note_333333aaaaaa', 'A title long enough that its slug is cut at forty-eight characters, then trimmed', { kind: 'reference', body: '' }),
  note('note_444444bbbbbb', 'Café – “quoted”', { body: 'Line one\n\nLine two' })
])

export default out
