// Curriculum inputs the unit tests do not reach: ids that collide or hold anything, prerequisites
// named by id, title or slug in any case, a plan that loops, references to sources and sections
// that do not exist, lessons the learner removed, and section labels in many scripts.

const T0 = '2026-01-05T09:00:00.000Z'
const topic = (title, extra = {}) => ({ title, objective: ' Learn ' + title + ' ', prerequisites: [], sources: [], practice: ' Practise. ', gate: ' Show it. ', ...extra })
const raw = (milestones, extra = {}) => ({ summary: ' A plan. ', project: null, assumptions: [' One ', '', '  '], cadence: ' Weekly ', milestones, ...extra })
const ms = (title, topics) => ({ title, deliverable: ' Done ', topics })
const src = (id, title, sectionLabels) => ({ meta: { id, title }, sectionLabels })
const sources = [src('s1', 'Primer', ['p. 1', 'p. 2', 'p. 12', 'Eigenvalues', 'Chapter 3: Vectors']), src('s2', 'Notes', []), src('s1', 'Primer again', ['Intro', 'p. 25'])]

const prevTopic = (id, title, prerequisites = []) => ({ id, title, objective: '', prerequisites, sources: [], practice: '', gate: '' })
const previous = {
  version: 4,
  updatedAt: T0,
  summary: '',
  project: null,
  assumptions: [],
  cadence: '',
  milestones: [{ id: 'm1-old', title: 'Old', deliverable: '', topics: [prevTopic('kept-id', 'Vectors'), prevTopic('x'.repeat(126), 'Long one'), prevTopic('basis', 'Basis', ['kept-id'])] }],
  removed: ['Determinants', 'vectors ', 'Old idea']
}

const collide = raw(
  [
    ms('Part: One!', [
      topic('Vectors'),
      topic('vectors'),
      topic('Vectors!', { id: 'vectors' }),
      topic('  ', { id: '../../etc/passwd' }),
      topic('Long one'),
      topic('Long one again', { id: 'x'.repeat(126) }),
      topic('Emoji 🙂', { id: '🙂' }),
      topic('Item', { id: '' })
    ]),
    ms('Empty', []),
    ms('Second part', [
      topic('Matrices', { prerequisites: ['VECTORS', 'vectors-2', 'Long One', ' item ', 'Matrices', 'later topic', 'nothing', 'vectors', '🙂'] }),
      topic('Later topic', { id: 'Later', prerequisites: ['../../etc/passwd', 'Untitled topic', 'matrices', 'MATRICES'] })
    ])
  ],
  { project: { title: '  ', deliverable: 'x' } }
)

const refs = raw(
  [
    ms('Reading', [
      topic('Pages', {
        sources: [
          { sourceId: 's1', section: 'page 12' },
          { sourceId: 's1', section: 'P.2', note: 'Look' },
          { sourceId: 's1', section: 'eigen' },
          { sourceId: 's1', section: 'p. 25-27' },
          { sourceId: 's1', section: 'chapter 3 vectors' },
          { sourceId: 's2', section: 'anything' },
          { sourceId: 's9', section: 'p. 1' },
          { sourceId: 'S1', section: 'p. 1' },
          { sourceId: 's1', section: '' }
        ]
      })
    ])
  ],
  { project: { title: ' Build ', deliverable: ' A thing ' } }
)

const loop = raw([ms('Loop', [topic('A', { prerequisites: ['B', 'C'] }), topic('B', { prerequisites: ['A'] }), topic('C', { prerequisites: ['B', 'A', 'a', 'b'] })])])

const plan = {
  version: 2,
  updatedAt: T0,
  summary: 'S',
  project: null,
  assumptions: [],
  cadence: '',
  milestones: [
    { id: 'm1-a', title: 'A', deliverable: '', topics: [prevTopic('a', 'A'), prevTopic('b', 'B', ['a']), prevTopic('c', 'C', ['a', 'b'])] },
    { id: 'm2-b', title: 'B', deliverable: '', topics: [prevTopic('d', 'D', ['b', 'c', 'b']), prevTopic('e', 'E', ['b', 'b'])] }
  ]
}
const many = Array.from({ length: 40 }, (_, i) => 'Gone ' + i)

const labels = [
  'Intro',
  'p. 1',
  'p. 12',
  'Page 3',
  'Eigenvalues',
  'Chapter 3: Vectors',
  'हिन्दी व्याकरण',
  'का',
  'ภาษาไทย',
  'Ελληνικά',
  'Русский язык',
  '日本語の本',
  '한국어',
  'עִבְרִית',
  'العَرَبِيَّة',
  'x²',
  'Ⅻ',
  'ｆｕｌｌ',
  'café',
  'cafe\u0301',
  '…',
  '§ 2.1',
  'Straße'
]

export default {
  validateCurriculum: [
    [collide, sources, null],
    [collide, sources, previous],
    [refs, sources, null],
    [refs, [], previous],
    [loop, sources, null],
    [raw([ms('Back', [topic('Determinants'), topic('Fresh')])]), [], previous]
  ],
  withoutTopic: [
    [plan, 'b'],
    [plan, 'a'],
    [plan, 'e'],
    [plan, 'zz'],
    [{ ...plan, removed: ['B', 'Other'] }, 'b'],
    [{ ...plan, removed: many }, 'd'],
    [{ ...plan, milestones: [plan.milestones[0], { id: 'm2-b', title: 'B', deliverable: '', topics: [prevTopic('d', 'D', ['c'])] }] }, 'd']
  ],
  matchSection: [
    ['page 12', labels],
    ['PAGES12', labels],
    ['pp.12', labels],
    ['p.\u3000 12', labels],
    ['page s 3', labels],
    ['pagess 3', labels],
    ['P 3', labels],
    ['p', labels],
    ['p.', labels],
    ['chapter 3 vectors', labels],
    ['Chapter 3 : Vectors', labels],
    ['कि', labels],
    ['हिन्दी', labels],
    ['ภาษ', labels],
    ['ελληνικα', labels],
    ['ΕΛΛΗΝΙΚΆ', labels],
    ['РУССКИЙ', labels],
    ['日本', labels],
    ['한국', labels],
    ['עברית', labels],
    ['العربية', labels],
    ['x2', labels],
    ['x²', labels],
    ['Ⅻ', labels],
    ['full', labels],
    ['café', labels],
    ['cafe', labels],
    ['§2.1', labels],
    ['2.1', labels],
    ['strasse', labels],
    ['STRASSE', labels],
    ['eigen values', labels],
    ['p. 1-12', labels],
    ['…', labels],
    ['intro', []],
    ['', labels],
    ['   ', labels]
  ]
}
