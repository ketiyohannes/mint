// Demo answers on inputs that reach every branch of demo.ts: each mode of a class, with and
// without sources, labels that are housekeeping or only locators, removed lessons, each check
// kind and help rung, both exercise languages, and text whose UTF-16 length differs from its
// UTF-8 length (accents, emoji, a German sharp s) where an answer slices or changes case.
const at = '2026-01-05T09:00:00.000Z'

const meta = (over = {}) => ({
  id: 'class_000000000001',
  title: 'Eigen',
  createdAt: at,
  updatedAt: at,
  stage: 'active',
  mode: 'course',
  mission: { topic: 'Eigen', why: 'I want to understand eigenvectors for ML', successLooksLike: [], constraints: [], outOfScope: [] },
  intake: { timeline: '', timePerWeek: '', sessionLength: '', priorExperience: '', preferences: '', materialsMode: 'own' },
  trustedDomains: ['wikipedia.org'],
  hue: 0,
  ...over
})

const source = (n, title, labels) => ({
  meta: { id: `src_00000000000${n}`, classId: 'class_000000000001', kind: 'pdf', title, origin: 'user', addedAt: at, wordCount: 300, sectionCount: labels.length },
  sectionLabels: labels
})

const ctx = (over = {}) => ({
  dir: '<tmp>/data/classes/class_000000000001',
  meta: meta(),
  sources: [],
  curriculum: null,
  contents: null,
  quickCourse: null,
  progress: {},
  records: [],
  glossary: [],
  independence: { level: 0, score: 0, defaultRung: 3, reason: 'Not enough evidence yet.', history: [], asks: 0 },
  ...over
})

const primer = source(2, 'Eigenvectors: a primer 📘', ['p. 1', 'Introduction', 'Vectors that keep their direction', 'The defining equation'])
const pages = source(3, 'Lecture notes', ['p. 1', 'p.2', 'P. 3', '12:30', '1:02:03', '123:00', 'p. 12', 'p 4'])
const housekeeping = source(4, 'Reader', ['Introduction', 'CONTENTS', 'references', 'Bibliography'])
const many = source(5, 'Long book', ['One', '', 'Two', 'Three', 'Four', 'Five', 'Six', 'Seven', 'Eight'])
const firstPages = source(6, 'Pages', ['p.1', 'P. 1', 'p1', 'Größe und Straße'])
const unlabeled = source(7, 'No sections', [])

const topic = (over = {}) => ({
  id: 'eigen-part-1',
  title: 'Eigen: part 1',
  objective: 'Understand and use the ideas in "p. 1".',
  prerequisites: [],
  sources: [{ sourceId: 'src_000000000002', section: 'p. 1', note: 'Read the whole section once.' }],
  practice: 'Explain it aloud in two minutes, then solve one small example.',
  gate: 'Explain it, apply it to a new case, and say how it differs from a nearby idea.',
  ...over
})

const curriculum = (removed) => ({
  version: 1,
  updatedAt: at,
  summary: 'A path.',
  project: null,
  assumptions: [],
  cadence: '',
  milestones: [],
  ...(removed ? { removed } : {})
})

const attempt = (n, kind, answer, result) => ({
  id: `att_00000000000${n}`,
  kind,
  prompt: 'Explain it.',
  answer,
  at,
  ...(result ? { verdict: { result, feedback: 'ok', misconceptions: [] } } : {})
})

const session = (over = {}) => ({
  id: 'ses_000000000002',
  classId: 'class_000000000001',
  topicId: 'eigen-part-1',
  type: 'learn',
  phase: 'explain',
  startedAt: at,
  prompts: {},
  attempts: [],
  ...over
})

const anchors = {
  general: { kind: 'general' },
  source: {
    kind: 'source',
    sourceId: 'src_000000000002',
    sectionLabel: 'The defining equation',
    ranges: [{ blockId: 's0b0', start: 0, end: 20 }],
    quote: '  Most   vectors change direction 😀 when a matrix acts on them, but eigenvectors only stretch, and this sentence runs on well past the cut of one hundred and forty characters.'
  },
  message: { kind: 'message', threadId: 'thr_000000000004', messageId: 'msg_000000000005', quote: 'what is a basis' },
  diagram: { kind: 'diagram', explorableId: 'exp_000000000009', elementId: 'vector', label: 'the vector' }
}

const thread = (anchor, rung, messages) => ({
  id: 'thr_000000000004',
  classId: 'class_000000000001',
  anchor,
  title: 'Ask',
  messages,
  rung,
  pinned: false,
  createdAt: at,
  updatedAt: at
})

const user = (n, text) => ({ id: `msg_00000000001${n}`, role: 'user', text, at })
const tutorMsg = (n, text) => ({ id: `msg_00000000002${n}`, role: 'tutor', text, at })

const spec = (params) => ({ engine: 'p5', title: 'Vectors', code: 'function draw() {}', elements: [{ id: 'vector', label: 'Vector', description: 'An arrow.' }], params, caption: '' })
const explorable = (params) => ({ id: 'exp_000000000009', classId: 'class_000000000001', spec: spec(params), prompt: 'vectors', kept: true, repairs: 0, createdAt: at })
const angle = { id: 'angle', label: 'Angle', min: 0, max: 180, step: 1, value: 40 }

const threadContext = (over) => ({ thread: thread(anchors.general, 4, [user(1, 'Explain it?')]), rung: 4, anchorContext: '', ...over })

const course = (title, n) => ({
  title,
  summary: 'A short read.',
  request: 'Teach me ' + title,
  minutes: 12,
  sections: Array.from({ length: n }, (_, i) => ({ id: `p${i + 1}`, title: ['The Problem behind İt', 'ÜBER Straße', 'Putting it to use'][i % 3], covers: 'x', minutes: 4 })),
  status: 'ready',
  createdAt: at,
  updatedAt: at
})

const note = (body) => ({ id: 'note_000000000011', classId: 'class_000000000001', kind: 'note', title: 'Mine', body, authoredBy: 'learner', createdAt: at, updatedAt: at })

const glossary = [
  { id: 'term_000000000003', term: 'eigenvector', definition: 'A vector the matrix only scales.', avoid: [], addedAt: at, updatedAt: at },
  { id: 'term_000000000004', term: 'eigenvalue', definition: 'The factor λ it is scaled by.', avoid: [], addedAt: at, updatedAt: at }
]

const long = 'Ünïcödé 😀 '.repeat(30)

export default {
  sourceProposals: [
    [ctx()],
    [ctx({ meta: meta({ mission: { ...meta().mission, topic: '' }, title: 'Linear  Algebra' }) })],
    [ctx({ meta: meta({ mission: { ...meta().mission, topic: '  C++ & Rust/ü 😀  is   fun? ' } }) })]
  ],
  diagnosticQuestions: [[ctx()], [ctx({ sources: [firstPages] })], [ctx({ sources: [source(8, 'Only page one', ['p. 1', 'P.1'])] })], [ctx({ sources: [unlabeled, primer] })]],
  diagnosticResult: [
    [{ questions: ['a', 'b', 'c'], answers: ['', 'I dont know at all what this one is about', 'NO IDEA but here are more words'] }],
    [{ questions: ['a', 'b', 'c', 'd'], answers: ['one two three four five six', 'I really am Not Sure about this one here', long, 'seven words in this answer right here ok'] }],
    [{ questions: ['a'], answers: ['five\u00a0words\u3000with odd spaces'] }],
    [{ questions: ['a', 'b'], answers: ['😀'.repeat(99) + 'ab ' + 'x '.repeat(10), 'one\ttwo\nthree four five six'] }]
  ],
  curriculum: [
    [ctx({ sources: [primer] })],
    [ctx({ sources: [pages], meta: meta({ intake: { ...meta().intake, sessionLength: '45 minutes', timePerWeek: '3 hours' } }) })],
    [ctx({ sources: [housekeeping] })],
    [ctx({ sources: [many, primer] })],
    [ctx({ sources: [] })],
    [ctx({ sources: [unlabeled] })],
    [ctx({ sources: [pages], curriculum: curriculum(['EIGEN: PART 2', 'p. 12']) })],
    [ctx({ sources: [many], curriculum: curriculum(['two', 'Five']) })],
    [ctx({ sources: [source(9, 'Titles', ['Größe und Straße 😀 über alles: a very long section title that goes on', 'Ünïcödé — the “quoted” part!', 'C++ & Rust/ü'])] })]
  ],
  contents: [[ctx({ sources: [primer] })], [ctx({ sources: [pages, many, housekeeping] })], [ctx({ sources: [] })], [ctx({ sources: [unlabeled] })]],
  quickPlan: [
    ['Please teach me a short course on binary search. Thanks', null],
    ["I'd like to learn how hashing works?", 6],
    ['Explain about Rust lifetimes\nmore', 7],
    ['   ', 20],
    ['', 5.5],
    ['WRITE ME A QUICK COURSE ABOUT ünïcode 😀 and things more than six words here', 30],
    ['ßtraße is a word', 1],
    ['help me understand the Fourier transform!', 25]
  ],
  quickSection: [
    [course('Binary Search', 3), 0],
    [course('Binary Search', 3), 1],
    [course('Binary Search', 3), 2],
    [course('İSTANBUL Straße 😀', 1), 0]
  ],
  brief: [
    [ctx(), topic()],
    [ctx({ meta: meta({ mission: { ...meta().mission, why: '' }, title: 'Linear algebra...' }) }), topic({ sources: [] })],
    [ctx({ meta: meta({ mission: { ...meta().mission, why: 'Read ML papers?!.' } }) }), topic({ title: 'Größe 😀' })]
  ],
  checkPrompt: [
    [topic(), 'explain'],
    [topic(), 'apply'],
    [topic(), 'distinguish'],
    [topic({ title: 'Programming in Zig' }), 'apply'],
    [topic({ title: 'functional style', objective: 'codes and programs' }), 'apply'],
    [topic({ title: 'Generics', objective: 'TypeScript and Rust', practice: '' }), 'apply'],
    [topic({ title: 'Loops', objective: 'Write a Function', practice: 'in JavaScript' }), 'apply'],
    [topic({ title: 'ícode', objective: 'x', practice: '' }), 'apply'],
    [topic({ title: 'Recoding', objective: 'decoding', practice: '' }), 'apply'],
    [topic({ title: 'An algorithm' }), 'distinguish']
  ],
  verdict: [
    ['', 'explain', []],
    ['one two three four five six seven', 'explain', []],
    ['one two three four five six seven eight', 'apply', []],
    ['w '.repeat(24), 'distinguish', []],
    ['w '.repeat(25), 'explain', []],
    ["I don't know but here are many many many more words to count up", 'explain', [attempt(1, 'explain', 'w '.repeat(30), 'fail')]],
    ['three more words', 'apply', [attempt(1, 'apply', 'one two three four five', 'fail')]],
    ['three more words', 'apply', [attempt(1, 'apply', 'w '.repeat(10)), attempt(2, 'apply', 'w '.repeat(12), 'partial')]]
  ],
  wrap: [
    [topic(), session()],
    [topic(), session({ attempts: [attempt(1, 'explain', 'It stays on its line. Only its length changes! Really.', 'pass'), attempt(2, 'apply', 'x', 'fail')] })],
    [topic({ title: 'Größe' }), session({ attempts: [attempt(1, 'explain', long, 'pass'), attempt(2, 'distinguish', 'b', 'pass'), attempt(3, 'apply', 'c')] })],
    [topic(), session({ attempts: [attempt(1, 'apply', 'No sentence end here at all and it is long ' + '😀'.repeat(120), 'pass')] })]
  ],
  tutorReply: [
    [threadContext({ rung: 1, thread: thread(anchors.source, 1, [user(1, 'Why?'), tutorMsg(1, 'Because.')]) })],
    [threadContext({ rung: 2, thread: thread(anchors.source, 2, [user(1, 'Why?')]) })],
    [threadContext({ rung: 3, thread: thread(anchors.message, 3, [user(1, 'Why?')]) })],
    [threadContext({ rung: 4, thread: thread(anchors.source, 4, [user(1, long), tutorMsg(1, 'x')]) })],
    [threadContext({ rung: 4, thread: thread(anchors.general, 4, [tutorMsg(1, 'Only the tutor spoke.')]) })],
    [threadContext({ rung: 2, thread: thread(anchors.diagram, 2, [user(1, 'What is this?')]), explorable: explorable([angle]) })],
    [threadContext({ rung: 2, thread: thread(anchors.diagram, 2, [user(1, 'What is this?')]), explorable: explorable([]) })],
    [threadContext({ rung: 2, thread: thread(anchors.diagram, 2, [user(1, 'What is this?')]) })],
    [threadContext({ session: session({ phase: 'read' }), studyDraft: { kind: 'explain', text: '   ' } })],
    [threadContext({ session: session({ phase: 'wrap' }), studyDraft: { kind: 'explain', text: '  one two  three four five six seven eight nine ten ' } })],
    [threadContext({ session: session({ phase: 'distinguish', endedAt: at }), studyDraft: { kind: 'explain', text: 'ignored' } })],
    [threadContext({ session: session({ phase: 'apply' }) })]
  ],
  glossaryCheck: [
    ['Eigenspace', 'too short'],
    ['Eigenspace', '  All the eigenvectors for one eigenvalue, plus zero.  '],
    ['Größe', 'one two three four five']
  ],
  diagram: [['show "the ünïcode 😀 arrow — and more-words here" please'], ['ßig ǆungla things'], ['😀 !!!'], ['""'], ['say "" and "second quote"']],
  reference: [
    [ctx({ glossary }), topic()],
    [ctx(), null]
  ],
  noteReview: [[note('Short note.')], [note('w '.repeat(20))], [note('w '.repeat(19))]],
  intakeQuestions: [
    [ctx({ meta: meta({ title: 'New class' }) }), 'I want to learn linear algebra. Then more!'],
    [ctx({ meta: meta({ title: 'New class' }) }), ''],
    [ctx({ meta: meta({ title: 'New class' }) }), 'teach me ünïcode 😀 and the rest of it all please'],
    [ctx({ meta: meta({ title: 'New class' }), sources: [primer] }), 'anything'],
    [ctx({ sources: [primer, pages] }), 'anything'],
    [ctx({ meta: meta({ title: 'New class' }) }), 'Study'],
    [ctx({ meta: meta({ title: 'New class' }) }), 'ßtraße?']
  ],
  quiz: [
    [ctx(), 'eigenvalues'],
    [ctx({ sources: [primer] }), long],
    [ctx({ sources: [unlabeled] }), '']
  ],
  exercise: [
    ['js please', 'javascript'],
    ['anything 😀', null]
  ],
  codeReview: [
    [0, 0],
    [1, 3]
  ]
}
