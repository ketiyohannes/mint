// What golden records: pure parts of today's TypeScript, module by module. A function is replayed
// on every input the unit tests gave it; "tests" keeps only the calls a test file makes itself,
// for functions whose other callers pass state that a single run makes up (paths, times, ids).
// "html" answers are stored as a tree of elements and text, so markup formatting is not compared.
// To replay a function on more inputs than the tests give it, list them in
// blood/golden/inputs/<module path>.mjs (see blood/scripts/golden --help), not here.

export const MODULES = [
  { path: 'src/main/sources/net.ts', fns: ['dispositionFileName', 'isPrivateAddress', 'domainOf', 'isDomainAllowed'] },
  { path: 'src/shared/links.ts', fns: ['linksIn', 'linksFromInput', 'normalizeDomain'], consts: ['MAX_LINKS'] },
  { path: 'src/main/sources/links.ts', fns: ['resolveLink', 'signInWall', 'refusalMessage'] },
  { path: 'src/main/sources/youtube.ts', fns: ['parseYouTubeId', 'parseYouTubePlaylistId', 'transcriptFromText', 'parseTimedText'], consts: ['NO_TRANSCRIPT_MESSAGE', 'MAX_PLAYLIST_VIDEOS'] },
  {
    path: 'src/main/sources/normalize.ts',
    fns: ['collapseWhitespace', 'truncateLabel', 'formatTimestamp', 'splitLongText', 'normalizeSections', 'chunkIntoParts', 'wordCount', 'toAgentMarkdown', 'titleFromFileName']
  },
  { path: 'src/main/sources/expand.ts', consts: ['READABLE_EXTENSIONS'] },
  { path: 'src/main/store/fsutil.ts', fns: ['slugify'] },
  // Written from a 400 ms timer, so the states the unit tests export depend on timing: only the
  // fixed inputs in blood/golden/inputs/src/main/store/exports.mjs are replayed.
  {
    path: 'src/main/store/exports.ts',
    fns: ['missionMd', 'curriculumMd', 'contentsMd', 'quickCourseMd', 'resourcesMd', 'glossaryMd', 'recordFileName', 'recordMd', 'noteFileName', 'noteMd'].map((name) => ({ name, from: 'tests' }))
  },
  {
    path: 'src/main/learning/engine.ts',
    fns: ['emptyProgress', 'isMastered', 'requireChecks', 'recomputeProgress', 'nextTopicId', 'reviewsDue', 'applyCheck', 'applyReviewOutcome', 'computeIndependence', 'appendHistory'],
    consts: ['REVIEW_DAYS']
  },
  { path: 'src/main/learning/curriculum.ts', fns: ['validateCurriculum', 'withoutTopic', 'matchSection'] },
  { path: 'src/main/learning/contents.ts', fns: ['validateContents'] },
  { path: 'src/main/learning/quick.ts', fns: ['hasToolCallMarkup', 'earlierPartsContext', 'cleanMinutes', 'validateQuickPlan', 'cleanSectionBody'] },
  { path: 'src/shared/curriculum.ts', fns: ['allTopics', 'findTopic'] },
  {
    path: 'src/shared/focus.ts',
    fns: ['sanitizeFocus', 'phaseLength', 'remaining', 'isRunning', 'start', 'pause', 'advance', 'clock'],
    consts: ['DEFAULT_FOCUS', 'FOCUS_LIMITS', 'PHASE_NAME', 'IDLE_FOCUS']
  },
  { path: 'src/shared/depth.ts', fns: ['isStudyDepth', 'depthChecks', 'sessionChecks', 'sessionPhases'], consts: ['DEFAULT_STUDY_DEPTH', 'STUDY_DEPTHS', 'PHASE_LABEL'] },
  {
    path: 'src/shared/mode.ts',
    fns: ['classMode', 'readingTime', 'quickStreamId', 'quickStreamSection', 'explainRequest'],
    consts: ['MODE_LABEL', 'MODE_HINT', 'QUICK_LENGTHS', 'QUICK_MIN_MINUTES', 'QUICK_MAX_MINUTES']
  },
  { path: 'src/shared/answer.ts', fns: ['parseAnswer', 'formatAnswer'] },
  { path: 'src/shared/quote.ts', fns: ['quoteMessage', 'splitQuoted', 'titleText'] },
  { path: 'src/shared/directives.ts', fns: ['parseDirective', 'splitDirectives', 'extractDirectives'] },
  { path: 'src/shared/languages.ts', fns: ['languageFromName', 'languageLabel'], consts: ['CODE_LANGUAGES', 'LANGUAGE_IDS'] },
  {
    path: 'src/shared/appearance.ts',
    fns: ['isPaletteId', 'isThemePref', 'getPalette', 'resolvePalette', 'isFontId', 'isMonoFontId', 'isFontSize', 'getFont', 'getMonoFont', 'getFontSize'],
    consts: ['PALETTE_TOKEN_NAMES', 'PALETTES', 'LIGHT_PALETTES', 'DARK_PALETTES', 'DEFAULT_THEME', 'FONTS', 'MONO_FONTS', 'FONT_SIZES', 'DEFAULT_FONT', 'DEFAULT_MONO_FONT', 'DEFAULT_FONT_SIZE']
  },
  {
    path: 'src/shared/diagramProtocol.ts',
    fns: ['isSandboxMessage', 'isRunnerMessage'],
    consts: ['DIAGRAM_SANDBOX_URL', 'DIAGRAM_SANDBOX_CSP', 'SANDBOX_LIMITS', 'CODE_RUNNER_URL', 'CODE_RUNNER_CSP']
  },
  { path: 'src/main/store/settingsStore.ts', classes: { SettingsStore: ['update'] }, consts: ['DEFAULT_TRUSTED_DOMAINS', 'DEFAULT_SETTINGS'] },
  { path: 'src/main/services/diagrams.ts', fns: ['sanitizeDiagram'] },
  { path: 'src/main/windows.ts', fns: ['checkMessage'], consts: ['POPOUT_SIZES'] },
  { path: 'src/main/updater.ts', fns: ['releaseNotes'] },
  { path: 'src/main/pedagogy/teach.ts', fns: ['parseSections', 'teach'], consts: ['TEACH_SECTIONS'] },
  { path: 'src/main/jobs/format.ts', fns: ['tutor'], consts: ['FORMAT_RULES', 'WRITING_RULES'] },
  { path: 'src/main/jobs/diagramContract.ts', consts: ['DIAGRAM_CONTRACT'] },
  { path: 'src/main/jobs/context.ts', fns: ['describeClass', 'describeTopic'], consts: ['QUICK_COURSE_FILE'] },
  // Every job schema as the strict JSON schema the harnesses get, and every answer checked against it.
  { path: 'src/main/jobs/schemas.ts', schemas: true },
  {
    path: 'src/main/jobs/index.ts',
    jobs: true,
    fns: [
      'proposeSources',
      'diagnosticQuestions',
      'assessDiagnostic',
      'planCurriculum',
      'listContents',
      'planQuickCourse',
      'writeQuickSection',
      'writeBrief',
      'checkPrompt',
      'judgeCheck',
      'wrapSession',
      'describeStudyBox',
      'tutorReply',
      'intakeQuestions',
      'makeQuiz',
      'makeExercise',
      'reviewCode',
      'checkGlossaryTerm',
      'createDiagram',
      'repairDiagram',
      'draftReference',
      'reviewNote'
    ]
  },
  { path: 'src/main/agents/claude.ts', fns: ['claudeSystemPrompt', 'parseJsonLoose'] },
  {
    path: 'src/renderer/src/lib/markdown.ts',
    env: 'jsdom',
    fns: ['extractMath', { name: 'renderMarkdown', html: true }, { name: 'renderMath', html: true }, { name: 'markdownToNoteHtml', html: true }]
  },
  { path: 'src/renderer/src/lib/codeLanguages.ts', env: 'jsdom', fns: ['indentSize', 'highlightLines', { name: 'highlightHtml', html: true }] },
  { path: 'src/renderer/src/lib/anchors.ts', env: 'jsdom', fns: ['segmentText', 'findQuote'] }
]

export const fnSpec = (f) => (typeof f === 'string' ? { name: f, from: 'any' } : { from: 'any', ...f })
