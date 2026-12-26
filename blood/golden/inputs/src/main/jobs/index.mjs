// Replay swaps a job's harness for a Demo one that keeps its requests; this stands in for it and
// is written down like the unit tests' DemoRuntime.
const runtime = new (class DemoRuntime {})()

const topic = {
  id: 'eigen-part-1',
  title: 'Eigen: part 1',
  objective: 'Understand and use the ideas in "p. 1".',
  prerequisites: [],
  sources: [{ sourceId: 'src_000000000002', section: 'p. 1', note: 'Read the whole section once.' }],
  practice: 'Explain it aloud in two minutes, then solve one small example.',
  gate: 'Explain it, apply it to a new case, and say how it differs from a nearby idea.'
}

const ctx = {
  dir: '<tmp>/data/classes/class_000000000001',
  meta: {
    id: 'class_000000000001',
    title: 'Eigen',
    createdAt: '2026-01-05T09:00:00.000Z',
    updatedAt: '2026-01-05T09:00:00.000Z',
    stage: 'active',
    mode: 'course',
    mission: { topic: 'Eigen', why: 'I want to understand eigenvectors for ML', successLooksLike: [], constraints: [], outOfScope: [] },
    intake: { timeline: '', timePerWeek: '', sessionLength: '30 minutes', priorExperience: 'Some basics', preferences: '', materialsMode: 'own' },
    trustedDomains: ['wikipedia.org'],
    hue: 0
  },
  sources: [
    {
      meta: {
        id: 'src_000000000002',
        classId: 'class_000000000001',
        kind: 'pdf',
        title: 'Eigenvectors and Eigenvalues: A Short Primer',
        origin: 'user',
        addedAt: '2026-01-05T09:00:00.000Z',
        wordCount: 339,
        sectionCount: 1
      },
      sectionLabels: ['p. 1']
    }
  ],
  curriculum: {
    version: 1,
    updatedAt: '2026-01-05T09:00:00.000Z',
    summary: 'A 1-milestone path through Eigen.',
    project: { title: 'Teach Eigen back', deliverable: 'A one-page explainer.' },
    assumptions: [],
    cadence: 'Two or three short sessions per week.',
    milestones: [{ id: 'm1-foundations-of-eigen', title: 'Foundations of Eigen', deliverable: 'Explain the core ideas.', topics: [topic] }]
  },
  contents: null,
  quickCourse: null,
  progress: {},
  records: [],
  glossary: [
    {
      id: 'term_000000000003',
      term: 'eigenvector',
      definition: 'A vector the matrix only scales.',
      avoid: [],
      addedAt: '2026-01-05T09:00:00.000Z',
      updatedAt: '2026-01-05T09:00:00.000Z'
    }
  ],
  independence: { level: 0, score: 0, defaultRung: 3, reason: 'Not enough evidence yet.', history: [], asks: 0 }
}

const at = '2026-01-05T09:00:00.000Z'
const env = (over = {}) => ({ runtime, ctx: { ...ctx, ...over } })
const withMeta = (over, rest = {}) => env({ meta: { ...ctx.meta, ...over }, ...rest })

const quickCourse = {
  title: 'Größe 😀 search',
  summary: 'A short read.',
  request: 'Teach me binary search ünïcode',
  minutes: 12,
  sections: [
    { id: 'p1', title: 'The problem', covers: 'Why it matters.', minutes: 4, body: 'Part one, written. 😀 ' + 'w '.repeat(40) },
    { id: 'p2', title: 'How it works', covers: 'The idea.', minutes: 4, body: '<invoke name="Read">tool markup</invoke> then prose.' },
    { id: 'p3', title: 'Using it', covers: 'One case.', minutes: 4 }
  ],
  status: 'writing',
  createdAt: at,
  updatedAt: at
}

const contents = {
  updatedAt: at,
  summary: 'This is "Eigen".',
  items: [
    { id: 'what-an-eigenvector-is', title: 'What an eigenvector is', summary: 'The idea.', sources: [{ sourceId: 'src_000000000002', section: 'p. 1' }] },
    { id: 'computing-them', title: 'Computing them', summary: 'How.', sources: [] }
  ]
}

const records = [
  { id: 'lr_000000000004', number: 1, slug: 'old', title: 'Old note', body: 'Replaced.', evidence: '"x"', kind: 'understanding', createdAt: at, supersededBy: 'lr_000000000005' },
  { id: 'lr_000000000005', number: 2, slug: 'new', title: 'Can explain eigenvectors', body: 'Explained them in their own words. Größe 😀', evidence: '"y"', kind: 'understanding', createdAt: at }
]

const progress = {
  'eigen-part-1': {
    topicId: 'eigen-part-1',
    status: 'in-progress',
    checks: { explain: { passed: true }, apply: { passed: false }, distinguish: { passed: false } },
    reviewStage: 0,
    required: ['explain', 'apply', 'distinguish'],
    lastStudiedAt: at
  }
}

const previous = { ...ctx.curriculum, version: 2, removed: ['Old lesson', 'Größe 😀'] }

const second = {
  ...topic,
  id: 'eigen-part-2',
  title: 'Eigen: part 2 ünï',
  prerequisites: ['eigen-part-1', 'missing-topic'],
  sources: [
    { sourceId: 'src_000000000002', section: 'p. 1', note: '' },
    { sourceId: 'src_000000000099', section: 'Elsewhere', note: 'Not a source of this class.' }
  ],
  practice: '',
  gate: ''
}

const diag = {
  questions: ['What do you know?', 'What is it about?', 'What do you expect?'],
  answers: ['  I used matrices for 3D graphics in a game engine.  ', '   ']
}
const assessed = { ...diag, answers: [...diag.answers, 'More.'], result: { summary: 'Some background.', startingLevel: 'some prior knowledge', records: [] } }

const brief = {
  win: 'Explain it.',
  whyItMatters: 'ML.',
  readings: [
    { sourceId: 'src_000000000002', section: 'p. 1', note: 'Look for λ.' },
    { sourceId: 'src_000000000099', section: 'x', note: '' }
  ],
  questions: ['What is λ?', 'Why 😀?']
}

const attempt = (n, kind, answer, verdict) => ({ id: `att_00000000000${n}`, kind, prompt: 'Explain it.', answer, at, ...(verdict ? { verdict } : {}) })
const failed = { result: 'fail', feedback: 'Not yet.', misconceptions: ['Thinks λ is a vector', 'Mixes up rows'] }
const passed = { result: 'pass', feedback: 'Good.', misconceptions: [] }

const session = (over = {}) => ({
  id: 'ses_000000000002',
  classId: 'class_000000000001',
  topicId: 'eigen-part-1',
  type: 'learn',
  phase: 'apply',
  startedAt: at,
  prompts: {},
  attempts: [],
  ...over
})

const thread = (anchor, rung, messages) => ({ id: 'thr_000000000004', classId: 'class_000000000001', anchor, title: 'Ask', messages, rung, pinned: false, createdAt: at, updatedAt: at })
const message = (n, role, text, rung) => ({ id: `msg_00000000001${n}`, role, text, at, ...(rung ? { rung } : {}) })
const talk = [message(1, 'user', 'What is λ? 😀'), message(2, 'tutor', 'Look again.', 2), message(3, 'user', 'Is it the scale?')]
const sourceAnchor = { kind: 'source', sourceId: 'src_000000000002', sectionLabel: 'p. 1', ranges: [{ blockId: 's0b0', start: 0, end: 20 }], quote: 'Most vectors change direction.' }
const spec = {
  engine: 'p5',
  title: 'Vectors',
  code: 'function draw() {}',
  elements: [
    { id: 'vector', label: 'Vector', description: 'An arrow.' },
    { id: 'origin', label: 'Origin', description: 'Start.' }
  ],
  params: [{ id: 'angle', label: 'Angle', min: 0, max: 180, step: 1, value: 40 }],
  caption: 'Drag it.'
}
const explorable = { id: 'exp_000000000009', classId: 'class_000000000001', spec, prompt: 'vectors', kept: true, repairs: 0, createdAt: at }
const chat = (anchor, rung, over = {}) => ({ thread: thread(anchor, rung, talk), rung, anchorContext: '', ...over })

const exercise = (language) => ({ title: 'Scale a vector', prompt: 'Write `scale(v, k)`.', language, starter: '', tests: 'test()', hint: 'Map it.' })
const run = (over) => ({ ok: false, output: [], tests: [], ...over })
const note = (body, authoredBy = 'learner') => ({ id: 'note_000000000011', classId: 'class_000000000001', kind: 'note', title: 'Mine 😀', body, authoredBy, createdAt: at, updatedAt: at })

export default {
  proposeSources: [
    [env(), 'eigenvalues for ML 😀', ['https://en.wikipedia.org/wiki/Eigenvalues', 'https://khanacademy.org/x']],
    [withMeta({ trustedDomains: [] }), '', []]
  ],
  diagnosticQuestions: [[withMeta({ mode: 'simple' }, { contents })], [withMeta({ mode: 'quick' }, { sources: [], quickCourse })]],
  assessDiagnostic: [
    [env(), diag],
    [withMeta({ mission: { ...ctx.meta.mission, why: '' } }), { questions: [], answers: [] }]
  ],
  planCurriculum: [
    [env({ curriculum: previous, records, progress }), assessed, 'The learner asked for more practice. Größe 😀'],
    [env({ curriculum: null }), null, '']
  ],
  listContents: [[withMeta({ mode: 'simple' }, { contents })], [withMeta({ mode: 'simple' }, { contents: { ...contents, items: [] }, sources: [] })]],
  planQuickCourse: [
    [withMeta({ mode: 'quick' }, { sources: [] }), 'Teach me Größe 😀', null],
    [withMeta({ mode: 'quick' }), 'binary search', 7.5]
  ],
  writeQuickSection: [
    [withMeta({ mode: 'quick' }, { sources: [], quickCourse }), quickCourse, 0, () => {}, true],
    [withMeta({ mode: 'quick' }, { quickCourse }), quickCourse, 2, () => {}, false],
    [withMeta({ mode: 'quick' }, { sources: [], quickCourse }), quickCourse, 1, () => {}]
  ],
  writeBrief: [
    [env({ progress, records }), second, 'review'],
    [withMeta({ mode: 'course' }, { sources: [] }), topic, 'learn']
  ],
  checkPrompt: [
    [env(), topic, undefined, 'explain'],
    [env(), topic, { ...brief, questions: [] }, 'explain'],
    [env(), second, brief, 'apply'],
    [env(), second, brief, 'distinguish']
  ],
  judgeCheck: [
    [env(), topic, 'explain', 'Explain it.', '   ', '', []],
    [env(), second, 'apply', 'Apply it.', '  λ scales it 😀  ', 'p. 1 of the primer', [attempt(1, 'apply', 'first try', failed), attempt(2, 'apply', 'second try')]],
    [env(), topic, 'distinguish', 'Distinguish it.', 'It differs from a basis because a basis spans the space.', 'notes']
  ],
  wrapSession: [
    [env(), second, session({ type: 'review', attempts: [attempt(1, 'explain', 'It is scaled.', failed), attempt(2, 'apply', 'λ = 2', passed), attempt(3, 'distinguish', 'n/a')] })],
    [env(), topic, session({ attempts: [] })]
  ],
  describeStudyBox: [
    [
      ctx,
      session({
        type: 'review',
        phase: 'explain',
        brief,
        prompts: { explain: 'Explain λ.', apply: 'Apply it.', distinguish: '' },
        codeChecks: { apply: 'python' },
        attempts: [attempt(1, 'explain', 'It is scaled.', failed), attempt(2, 'explain', 'λ scales it.', passed), attempt(3, 'apply', 'print(1)')]
      }),
      topic,
      { kind: 'apply', text: 'def f(): ' + 'x'.repeat(2100) },
      ['brief', 'explain', 'apply', 'wrap']
    ],
    [ctx, session({ endedAt: at, wrap: { summary: 'Done well 😀.', records: [], terms: [] } }), undefined, { kind: 'explain', text: '   ' }],
    [ctx, session({ phase: 'distinguish', prompts: { distinguish: 'How does it differ?' } }), second]
  ],
  tutorReply: [
    [env(), chat(sourceAnchor, 1, { anchorContext: 'Around the passage.' }), () => {}],
    [env(), chat({ kind: 'message', threadId: 'thr_000000000004', messageId: 'msg_000000000011', quote: 'Look again.' }, 2, { anchorContext: 'Look again.' }), () => {}],
    [env(), chat({ kind: 'diagram', explorableId: 'exp_000000000009', elementId: 'origin', label: 'Origin' }, 3, { explorable }), () => {}],
    [env(), chat({ kind: 'diagram', explorableId: 'exp_000000000009', elementId: 'gone', label: 'Gone' }, 4, { explorable }), () => {}],
    [env(), chat({ kind: 'general', context: 'Asked from the plan.' }, 4, { explorable }), () => {}],
    [withMeta({ mode: 'quick' }, { sources: [], quickCourse }), chat({ kind: 'general' }, 2), () => {}],
    [withMeta({ mode: 'quick' }, { quickCourse }), chat({ kind: 'general' }, 3), () => {}],
    [withMeta({ mode: 'simple' }, { contents }), chat({ kind: 'general' }, 1), () => {}],
    [
      env({ records, progress }),
      chat({ kind: 'general' }, 4, { session: session({ brief }), sessionTopic: topic, sessionSteps: ['brief', 'apply'], studyDraft: { kind: 'apply', text: 'λ = 3' } }),
      () => {}
    ]
  ],
  makeExercise: [
    [env(), 'web 😀', 'javascript'],
    [env(), '', null]
  ],
  reviewCode: [
    [
      env(),
      exercise('javascript'),
      'function scale() {}',
      run({
        error: 'TypeError: x',
        output: Array.from({ length: 45 }, (_, i) => `line ${i}`),
        tests: [
          { name: 'scales', pass: false, message: 'expected [3, 6]' },
          { name: 'keeps', pass: true }
        ]
      }),
      () => {}
    ],
    [env(), exercise('python'), '', run({ ok: true }), () => {}]
  ],
  checkGlossaryTerm: [[env(), 'Größe 😀', 'Size.', 'In the reading on p. 1.']],
  createDiagram: [[env(), 'show λ 😀', 'The passage about eigenvectors.']],
  repairDiagram: [[env(), spec, 'ReferenceError: foo is not defined 😀']],
  draftReference: [
    [{ runtime, ctx }, topic],
    [{ runtime, ctx }, null],
    [env({ glossary: [] }), second]
  ],
  reviewNote: [
    [env(), note('w '.repeat(25) + '😀'), () => {}],
    [env(), note('Short.', 'tutor-draft'), () => {}]
  ]
}
