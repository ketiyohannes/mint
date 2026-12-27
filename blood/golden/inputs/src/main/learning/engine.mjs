// Engine inputs the unit tests do not reach: topic ids JavaScript reads as array indices, ties and
// mixed timestamp forms in reviews, a topic listed twice, escalations out of order across threads,
// more than 20 asks and 12 checks, and a long trend.

const T0 = '2026-01-01T00:00:00.000Z'
const unchecked = { explain: { passed: false }, apply: { passed: false }, distinguish: { passed: false } }
const passed = { explain: { passed: true, at: T0, sessionId: 's' }, apply: { passed: true, at: T0, sessionId: 's' }, distinguish: { passed: true, at: T0, sessionId: 's' } }
const progress = (topicId, extra = {}) => ({ topicId, status: 'locked', checks: unchecked, reviewStage: 0, ...extra })
const mastered = (topicId, nextReviewAt, extra = {}) => ({ topicId, status: 'mastered', checks: passed, reviewStage: 1, lastStudiedAt: T0, nextReviewAt, ...extra })
const topic = (id, prerequisites = []) => ({ id, title: id, objective: '', prerequisites, sources: [], practice: '', gate: '' })
const plan = (...milestones) => ({
  version: 1,
  updatedAt: T0,
  summary: '',
  project: null,
  assumptions: [],
  cadence: '',
  milestones: milestones.map((topics, i) => ({ id: 'm' + (i + 1) + '-m', title: 'M', deliverable: '', topics }))
})

const numbered = plan([topic('b'), topic('10', ['b']), topic('2', ['10']), topic('a', ['2'])], [topic('0'), topic('01', ['0'])])
const twice = plan([topic('a'), topic('b', ['a'])], [topic('a', ['b']), topic('c', ['a', 'zz'])])
const later = plan([topic('a', ['b']), topic('b')])

const help = (id, at, threadId, rung, defaultRung, escalated) => ({ id, at, threadId, rung, defaultRung, escalated })
const attempt = (i, result) => ({ id: 'a' + i, kind: 'explain', prompt: '', answer: '', at: T0, ...(result ? { verdict: { result, feedback: '', misconceptions: [] } } : {}) })
const session = (id, attempts) => ({ id, classId: 'class_1', topicId: 't', type: 'learn', phase: 'wrap', startedAt: T0, prompts: {}, attempts })
const day = (d, h = 0) => '2026-02-' + String(d).padStart(2, '0') + 'T' + String(h).padStart(2, '0') + ':00:00.000Z'

const outOfOrder = [
  help('h3', day(3), 't1', 4, 3, true),
  help('h1', day(1), 't1', 3, 3, false),
  help('h2', day(2), 't1', 3, 3, false),
  help('h4', day(2, 12), 't1', 2, 3, true),
  help('h5', day(1), 't2', 4, 3, true),
  help('h6', day(4), 't2', 3, 3, false),
  help('h7', day(4), 't2', 4, 2, true),
  help('h8', day(2), 't1', 3, 3, false)
]
const many = []
for (let i = 0; i < 26; i++) many.push(help('q' + i, day(1 + (i % 9), i % 24), 't' + (i % 3), 1 + (i % 4), 3, i % 3 === 0))
const checks = (results) => [
  session(
    's1',
    results.slice(0, 7).map((r, i) => attempt(i, r))
  ),
  session(
    's2',
    results.slice(7).map((r, i) => attempt(i + 7, r))
  )
]
const thirteen = ['pass', 'fail', 'pass', null, 'partial', 'pass', 'pass', 'fail', 'pass', 'pass', 'pass', null, 'pass', 'pass', 'fail']
const emerging = [help('e1', day(1), 't', 4, 3, false), help('e2', day(2), 't', 4, 3, true), help('e3', day(3), 't', 4, 1, true)]

const trend = []
for (let i = 0; i < 120; i++) trend.push({ at: day(1 + (i % 28)), score: Math.round(i * 7.3) / 1000 })

export default {
  recomputeProgress: [
    [numbered, { 10: progress('10', { lastStudiedAt: T0 }), b: mastered('b', day(9)), 0: progress('0', { checks: { ...unchecked, apply: { passed: true, at: T0, sessionId: 's' } } }) }],
    [twice, { a: mastered('a', day(9)), b: progress('b', { required: ['explain'], checks: { ...unchecked, explain: { passed: true, at: T0, sessionId: 's' } } }) }],
    [later, { b: mastered('b', day(9)), a: progress('a', { lastStudiedAt: T0 }) }],
    [plan([topic('a')]), { a: progress('other') }]
  ],
  nextTopicId: [
    [numbered, { b: mastered('b', day(9)), 10: progress('10', { status: 'in-progress' }), 2: progress('2', { status: 'available' }), 0: progress('0', { status: 'available' }) }],
    [later, { a: progress('a', { status: 'in-progress' }), b: progress('b', { status: 'available' }) }],
    [twice, { a: progress('a', { status: 'in-progress' }), b: progress('b', { status: 'in-progress' }) }]
  ],
  reviewsDue: [
    [{ b: mastered('b', day(1)), 7: mastered('7', day(1)), a: mastered('a', day(1)), 3: mastered('3', day(1)), c: mastered('c', day(5)) }, new Date(day(2))],
    [
      { x: mastered('x', '2026-02-01T10:00:00+03:00'), y: mastered('y', '2026-02-01T10:00:00-03:00'), z: mastered('z', '2026-02-01T10:00Z'), w: mastered('w', '2026-02-01T10:00:00.5Z') },
      new Date(day(3))
    ],
    [{ a: mastered('a', day(2)), b: mastered('b', day(2, 1)), c: progress('c', { nextReviewAt: day(1) }) }, new Date(day(2))],
    [{ k: mastered('other', day(1)) }, new Date(day(1))]
  ],
  computeIndependence: [
    [outOfOrder, [], []],
    [outOfOrder, checks(thirteen), [{ at: T0, score: 0.5 }]],
    [many, [], []],
    [many, checks(thirteen), []],
    [emerging, checks(['fail', 'pass']), []],
    [[], checks(['pass', 'pass', 'pass', 'pass', 'pass']), []],
    [[help('o', day(1), 't', 2, 3, false)], checks(['pass', 'pass', 'pass', 'pass', 'pass', 'pass', 'pass', 'pass', 'pass']), []],
    [[help('x', day(1), 't', 4, 3, true), help('y', day(1), 't', 4, 3, true)], checks(['fail', 'fail', 'partial']), []]
  ],
  appendHistory: [
    [trend, 0.5, new Date(day(28, 5))],
    [[{ at: day(1, 10), score: 0.5 }], 0.5, new Date('2026-02-01T10:59:59.999Z')],
    [[{ at: day(1, 10), score: 0.5 }], 0.5, new Date('2026-02-01T11:00:00.000Z')],
    [[{ at: '2026-02-01T10:00:00+01:00', score: 0.5 }], 0.5, new Date('2026-02-01T09:30:00.000Z')],
    [[{ at: day(1, 10), score: 0.5 }], 0.51, new Date(day(1, 10))]
  ]
}
