// Every job schema on answers built to probe it: a valid one, each required key missing, a wrong
// type in each field, a wrong enum word, an unknown key, null; and raw JSON texts for the JSON
// differences between Blood and JSON.parse (blood/packages/agents/answer_tests.blood).

const SAMPLES = {
  SourceProposalsSchema: {
    proposals: [{ title: 'Eigenwerte – eine Einführung 📐', url: 'https://de.wikipedia.org/wiki/Eigenwert', kind: 'web', why: 'Geprüft.', covers: 'Die Grundlagen.' }]
  },
  DiagnosticQuestionsSchema: { questions: ['¿Qué sabes ya de los autovalores? 🤔', 'Explain λ in a sentence.'] },
  DiagnosticResultSchema: {
    summary: 'Tu as répondu à 2 questions sur 3.',
    startingLevel: 'quelques bases',
    records: [{ title: 'Knows λ', body: 'Explained it well 👍.', evidence: '"λ scales v"', kind: 'prior-knowledge' }]
  },
  CurriculumSchema: {
    summary: 'Ein Weg durch Eigenwerte 🧭.',
    project: { title: 'Erkläre es', deliverable: 'Eine Seite.' },
    assumptions: ['Reihenfolge stimmt.'],
    cadence: 'Zweimal pro Woche.',
    milestones: [
      {
        title: 'Grundlagen',
        deliverable: 'Erklären.',
        topics: [
          {
            id: 'eigen-über',
            title: 'Was ist λ?',
            objective: 'Verstehen 🎯.',
            prerequisites: [],
            sources: [{ sourceId: 'src_000000000002', section: 'p. 1', note: 'Lies alles.' }],
            practice: 'Erkläre es laut.',
            gate: 'Wende es an.'
          }
        ]
      }
    ]
  },
  BriefSchema: {
    win: 'Du kannst λ erklären.',
    whyItMatters: 'Es führt zu deinem Ziel 🚀.',
    readings: [{ sourceId: 'src_000000000002', section: 'p. 1', note: '' }],
    questions: ['Was ist $\\lambda$?']
  },
  CheckPromptSchema: { prompt: 'Écris une fonction 🐍.', answer: 'code', language: 'python' },
  VerdictSchema: { result: 'partial', feedback: 'Presque 👀 [[cite:src_1|p. 1|λ]].', misconceptions: ['λ est un vecteur'] },
  WrapSchema: {
    summary: 'Du hast λ erklärt 🎉.',
    records: [{ title: 'Kann λ', body: 'Bestanden.', evidence: '"λ skaliert"', kind: 'understanding' }],
    terms: [{ term: 'Eigenwert', definition: 'Der Faktor λ.', avoid: ['Wert'], evidence: 'Richtig benutzt.' }]
  },
  GlossaryCheckSchema: { accepted: true, feedback: 'Passt 👌.', definition: 'Ein Vektor, den A nur streckt.', avoid: [] },
  DiagramSchema: {
    engine: 'three',
    title: 'Drehung 🌍',
    code: 'function setup() {}',
    elements: [{ id: 'achse', label: 'Achse', description: 'Die Drehachse.' }],
    params: [{ id: 'winkel', label: 'Winkel (°)', min: -90, max: 90.5, step: 0.25, value: 0 }],
    caption: 'Ziehe den Regler.'
  },
  ReferenceDraftSchema: { title: 'Référence 📄', body: '## Idées clés\n- λ' },
  IntakeQuestionsSchema: {
    title: 'Álgebra lineal',
    intro: '¡Entendido! 🙂',
    questions: [{ header: 'Meta', question: '¿Qué quieres lograr?', multiSelect: true, options: [{ label: 'Entender', description: 'A fondo.' }] }]
  },
  QuizSchema: { title: 'Test ✅', questions: [{ prompt: 'Was macht A mit v?', options: ['Dreht', 'Streckt', 'Nichts', 'Kippt'], answer: 1, explanation: 'A v = λ v 🙂.' }] },
  ExerciseSchema: { title: 'Skaliere 📏', prompt: 'Schreibe `scale`.', language: 'javascript', starter: 'function scale(v, k) {}', tests: "test('a', () => {})", hint: 'Nutze map.' },
  ContentsSchema: { summary: 'Ein Artikel über λ 📚.', items: [{ title: 'Eigenwerte', summary: 'Was λ ist.', sources: [{ sourceId: 'src_000000000002', section: '§ 2 · Définition' }] }] },
  QuickPlanSchema: { title: 'Hashtabellen 🗂️', summary: 'Warum sie schnell sind.', minutes: 12.5, sections: [{ title: 'Das Problem', covers: 'Suchen.', minutes: 12.5 }] }
}

// The kinds of answer that each break one rule: a key missing, a value of the wrong type, an
// unknown key. Arrays are probed through their first item.
const wrong = (v) => (typeof v === 'string' ? [7, null] : typeof v === 'number' ? ['7', true] : typeof v === 'boolean' ? ['yes', 0] : Array.isArray(v) ? ['x', {}] : v === null ? ['none'] : [[], 'x'])

function probes(sample) {
  const out = []
  const walk = (value, rebuild) => {
    if (Array.isArray(value)) {
      if (value.length) walk(value[0], (x) => rebuild([x, ...value.slice(1)]))
      out.push(rebuild([]))
      return
    }
    if (!value || typeof value !== 'object') return
    out.push(rebuild({ ...value, unknownKey: 'ignored 🙈' }))
    for (const key of Object.keys(value)) {
      const { [key]: _gone, ...rest } = value
      out.push(rebuild(rest))
      for (const w of wrong(value[key])) out.push(rebuild({ ...value, [key]: w }))
      walk(value[key], (x) => rebuild({ ...value, [key]: x }))
    }
  }
  walk(sample, (x) => x)
  return out
}

// Strings get a wrong enum word; numbers whole, fractional and out of the safe range.
const extra = {
  SourceProposalsSchema: (s) => [{ proposals: [{ ...s.proposals[0], kind: 'Web' }] }, { proposals: [{ ...s.proposals[0], kind: 'video' }] }],
  DiagnosticResultSchema: (s) => [{ ...s, records: [{ ...s.records[0], kind: 'PriorKnowledge' }] }],
  CheckPromptSchema: (s) => [{ ...s, answer: 'Code' }],
  VerdictSchema: (s) => [{ ...s, result: 'PASS' }],
  WrapSchema: (s) => [{ ...s, records: [{ ...s.records[0], kind: 'prior_knowledge' }] }],
  DiagramSchema: (s) => [
    { ...s, engine: 'P5' },
    { ...s, params: [{ ...s.params[0], min: -1e300, value: 1e21 }] }
  ],
  QuizSchema: (s) => {
    const q = s.questions[0]
    return [1.5, -1, 1e21, 9007199254740991, -9007199254740991, 9007199254740992, -9007199254740992, -0].map((answer) => ({ ...s, questions: [{ ...q, answer }] }))
  },
  ExerciseSchema: (s) => [{ ...s, language: 'typescript' }],
  QuickPlanSchema: (s) => [
    { ...s, minutes: 0 },
    { ...s, minutes: -3 }
  ],
  // Many faults at once: the retry prompt quotes only the first six, in zod's order.
  CurriculumSchema: (s) => [
    {
      summary: 1,
      project: 'none',
      assumptions: [2],
      cadence: null,
      milestones: [{ title: 3, deliverable: 4, topics: [{ id: 5, title: 6, objective: 7, prerequisites: [8], sources: [{ sourceId: 9 }], practice: 10, gate: 11 }] }]
    },
    { ...s, project: null }
  ]
}

const inputs = {}
for (const [name, sample] of Object.entries(SAMPLES)) {
  const seen = new Set()
  const list = []
  for (const v of [sample, ...probes(sample), ...(extra[name]?.(sample) ?? []), null, [], 'text']) {
    const key = JSON.stringify(v)
    if (seen.has(key)) continue
    seen.add(key)
    list.push([v])
  }
  inputs[name + '.safeParse'] = list
}

// ReferenceDraftSchema's first four inputs were written by hand before this list existed.
inputs['ReferenceDraftSchema.safeParse'] = [
  [{ title: 'Eigen: reference', body: '## Key ideas' }],
  [{ title: 'Eigen: reference' }],
  [{ title: 1, body: '' }],
  [null],
  ...inputs['ReferenceDraftSchema.safeParse'].filter(([v]) => !(v === null))
]

const bytes = (s) => Buffer.from(s, 'latin1')
const nest = (n, inner) => '['.repeat(n) + inner + ']'.repeat(n)
const curriculum = JSON.stringify(SAMPLES.CurriculumSchema)
const quiz = (answer) => '{"title":"t","questions":[{"prompt":"p","options":["a","b"],"answer":' + answer + ',"explanation":"e"}]}'

export default {
  'ReferenceDraftSchema.safeParse': inputs['ReferenceDraftSchema.safeParse'],
  'ReferenceDraftSchema.fromText': [
    // Invalid UTF-8 inside a string, and a duplicate key: JSON.parse keeps the last one.
    [Buffer.from('{"title":"a","title":"Eigen \xff","body":"b"}', 'latin1')],
    // A trailing comma, which JSON.parse refuses before the schema sees anything.
    ['{"title":"a","body":"b",}'],
    // Bytes that are not UTF-8 read as U+FFFD: an overlong slash, a surrogate, a cut sequence, a lone continuation.
    [bytes('{"title":"\xc0\xaf","body":"b"}')],
    [bytes('{"title":"\xed\xa0\x80","body":"b"}')],
    [bytes('{"title":"\xe2\x82","body":"b"}')],
    [bytes('{"title":"\x80x\xf0\x9f\x98","body":"b"}')],
    [bytes('{"title":"\xf4\x90\x80\x80","body":"b"}')],
    // A leading byte order mark, which the text decoder drops.
    ['\ufeff{"title":"a","body":"b"}'],
    // An escaped lone surrogate, which JSON.parse keeps and UTF-8 cannot.
    ['{"title":"\\ud83d","body":"\\ud83d\\ude00 \\u00e9"}'],
    // An unknown field nested deeper than Blood reads, and one just inside its limit.
    ['{"title":"a","body":"b","deep":' + nest(127, '1') + '}'],
    ['{"title":"a","body":"b","deep":' + nest(128, '1') + '}'],
    ['{"title":"a","body":"b","deep":' + nest(200, '1') + '}'],
    // Nesting as deep as the whole answer: JSON.parse reads it and zod refuses an array.
    [nest(129, '')],
    [nest(256, '')],
    [nest(257, '')],
    // What both refuse before the schema.
    ['{"title":"a","body":"b"} {}'],
    ['{"title":"a",/* c */"body":"b"}'],
    ["{'title':'a','body':'b'}"],
    ['{"title":"a","body":"b\u0001"}'],
    [''],
    ['   '],
    ['{"title":"a","body":NaN}'],
    // Text around the value is fine.
    ['\n\t {"title":"a","body":"b"} \r\n'],
    ['{"title":"a","body":"b","title":"c"}'],
    ['{"title":"a","body":"b","__proto__":{"x":1}}']
  ],
  'CurriculumSchema.fromText': [
    // "project" may be null but not missing.
    [curriculum.replace(/"project":\{[^}]*\},/, '')],
    [curriculum.replace(/"project":\{[^}]*\}/, '"project":null')],
    // "summary" twice: the last one wins.
    [curriculum.replace('{"summary":', '{"summary":"first","summary":')]
  ],
  'QuizSchema.fromText': [
    [quiz('1.0')],
    [quiz('1e0')],
    [quiz('1E0')],
    [quiz('0.1e1')],
    [quiz('-0')],
    [quiz('9007199254740991')],
    [quiz('9007199254740993')],
    [quiz('-9007199254740993')],
    [quiz('123456789012345678901234567890')],
    [quiz('1e400')],
    [quiz('-1e400')],
    [quiz('1.5')],
    [quiz('"1"')],
    [quiz('01')],
    [quiz('+1')],
    [quiz('.5')],
    [quiz('1.')],
    [quiz('0x1')]
  ],
  'DiagramSchema.fromText': [
    ['{"engine":"p5","title":"t","code":"c","elements":[],"params":[{"id":"a","label":"A","min":1e-7,"max":1e21,"step":0.1,"value":123456789012345680000}],"caption":"c"}'],
    ['{"engine":"p5","title":"t","code":"c","elements":[],"params":[{"id":"a","label":"A","min":-1e-7,"max":1.5e300,"step":1e-300,"value":5e-324}],"caption":"c"}'],
    ['{"engine":"p5","title":"t","code":"c","elements":[],"params":[{"id":"a","label":"A","min":1e400,"max":1,"step":1,"value":1}],"caption":"c"}']
  ],
  ...Object.fromEntries(Object.entries(inputs).filter(([k]) => k !== 'ReferenceDraftSchema.safeParse'))
}
