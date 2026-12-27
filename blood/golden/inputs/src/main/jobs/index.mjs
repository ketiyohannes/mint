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

export default {
  draftReference: [
    [{ runtime, ctx }, topic],
    [{ runtime, ctx }, null]
  ]
}
