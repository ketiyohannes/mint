/**
 * Writes the JSON Electron mint really stores, with Electron's own code and the Demo tutor, into
 * blood/packages/model/testdata/electron/. See README.md in this folder for how to run it.
 */
import { afterAll, beforeAll, expect, it } from 'vitest'
import { cpSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync, mkdirSync, existsSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { createCore, type MintCore } from '../../../../src/main/app'
import type { Anchor, ClassBundle, Thread } from '@shared/types'

const repo = resolve(import.meta.dirname, '../../../..')
const out = resolve(import.meta.dirname, 'electron')
let dir: string
let core: MintCore

async function until<T>(fn: () => Promise<T | undefined | null | false>, ms = 30_000): Promise<T> {
  const end = Date.now() + ms
  for (;;) {
    const v = await fn()
    if (v) return v
    if (Date.now() > end) throw new Error('timed out')
    await new Promise((r) => setTimeout(r, 25))
  }
}

const get = (id: string): Promise<ClassBundle> => core.handlers.classes.get(id)
let stream = 0
const sid = () => `gen${++stream}`
const widgets = (b: ClassBundle) => new Set(b.threads.flatMap((t) => t.messages.flatMap((m) => (m.widget ? [m.widget.kind] : []))))

beforeAll(async () => {
  dir = mkdtempSync(join(tmpdir(), 'mint-model-testdata-'))
  core = createCore({
    dataDir: join(dir, 'data'),
    cipher: { available: () => true, encrypt: (p) => `enc:${p}`, decrypt: (c) => c.slice(4) },
    emitter: { stream: () => undefined, progress: () => undefined, classChanged: () => undefined },
    host: { platform: 'darwin', pickFiles: async () => [join(repo, 'tests/fixtures/e2e/eigen.md')], openPath: async () => undefined, openExternal: async () => undefined }
  })
  await core.handlers.settings.update({
    provider: 'demo',
    theme: 'midnight',
    font: 'literata',
    monoFont: 'fira-code',
    fontSize: 'lg',
    lessonView: 'tab',
    studyDepth: 'standard',
    tutorStyle: 'coach',
    focus: { focusMinutes: 50, shortBreakMinutes: 10, longBreakMinutes: 30, rounds: 3, autoStart: true, sound: false },
    trustedDomains: ['https://www.Example.org/x', 'mit.edu']
  })
})

afterAll(async () => {
  await core.dispose()
  rmSync(dir, { recursive: true, force: true })
})

it('writes a course, a simple class, a quick course and an older class', async () => {
  // A course started the way the interface starts one, with materials, then the intake chat.
  const course = await core.handlers.classes.start({ title: 'Linear algebra', paths: [join(repo, 'tests/fixtures/e2e/eigen.md')], mode: 'course' })
  await until(async () => (await get(course.id)).sources.length > 0)
  const first = await core.handlers.chat.send({ classId: course.id, message: 'I want to read ML papers', streamId: sid() })
  const asked = first.messages.find((m) => m.widget?.kind === 'questions')!
  const questions = asked.widget!.kind === 'questions' ? asked.widget!.questions : []
  const answers = Object.fromEntries(questions.map((q) => [q.id, [q.options[0].label]]))
  await core.handlers.chat.answer({ classId: course.id, threadId: first.id, messageId: asked.id, answer: { kind: 'questions', answers, note: 'Mostly evenings.' } })
  await until(async () => (await get(course.id)).curriculum)
  await until(async () => widgets(await get(course.id)).has('plan'))
  let b = await get(course.id)
  const chat = b.threads.find((t) => t.id === first.id)!
  await core.handlers.chat.command({ classId: course.id, threadId: chat.id, command: 'quiz', streamId: sid() })
  const withCode = await core.handlers.chat.command({ classId: course.id, threadId: chat.id, command: 'code', streamId: sid() })
  const code = withCode.messages.findLast((m) => m.widget?.kind === 'code')!
  await core.handlers.chat.answer({
    classId: course.id,
    threadId: chat.id,
    messageId: code.id,
    answer: {
      kind: 'code',
      code: 'print(1)',
      result: {
        ok: true,
        output: ['1'],
        tests: [
          { name: 'one', pass: true },
          { name: 'two', pass: false, message: 'expected 2' }
        ]
      },
      streamId: sid()
    }
  })
  const withQuiz = (await get(course.id)).threads.find((t) => t.id === chat.id)!
  const quiz = withQuiz.messages.find((m) => m.widget?.kind === 'quiz')!
  const quizLen = quiz.widget!.kind === 'quiz' ? quiz.widget!.questions.length : 0
  await core.handlers.chat.answer({ classId: course.id, threadId: chat.id, messageId: quiz.id, answer: { kind: 'quiz', choices: Array.from({ length: quizLen }, () => 0) } })
  const withDiagram = await core.handlers.chat.command({ classId: course.id, threadId: chat.id, command: 'diagram', arg: 'eigenvectors under a shear', streamId: sid() })
  await core.handlers.chat.command({ classId: course.id, threadId: chat.id, command: 'lesson', streamId: sid() })

  // A lesson worked through, with a coded answer, then finished.
  b = await get(course.id)
  let s = b.sessions[0]
  for (const phase of ['read', 'explain', 'apply'] as const) {
    s = await core.handlers.sessions.setPhase(course.id, s.id, phase)
    if (phase === 'explain')
      s = await core.handlers.sessions.submitCheck(
        course.id,
        s.id,
        phase,
        'An eigenvector is a vector whose direction the matrix keeps: applying the matrix only stretches or shrinks it by a number, the eigenvalue, which is why it shows the axes along which the transformation acts most simply.'
      )
    if (phase === 'apply')
      s = await core.handlers.sessions.submitCheck(
        course.id,
        s.id,
        phase,
        'Take a shear that keeps the horizontal axis fixed. The vector one zero lies on that axis, so the shear leaves it where it was, which means it is an eigenvector with eigenvalue one. Here is the check:\n\n```python\nprint([1 + 0, 0])\n```'
      )
  }
  s = await core.handlers.sessions.setPhase(course.id, s.id, 'wrap')
  await core.handlers.sessions.finish(course.id, s.id, [0], [0])

  // Side chats on every kind of anchor, help asked for, highlights, notes and the glossary.
  b = await get(course.id)
  const doc = await core.handlers.sources.get(course.id, b.sources[0].id)
  const block = doc.sections[0].blocks[0]
  const source: Extract<Anchor, { kind: 'source' }> = {
    kind: 'source',
    sourceId: doc.id,
    sectionLabel: doc.sections[0].label,
    ranges: [{ blockId: block.id, start: 0, end: 12 }],
    quote: block.text.slice(0, 12)
  }
  const side = await core.handlers.threads.create({ classId: course.id, anchor: source, message: 'What does this mean?', streamId: sid() })
  const reply = side.messages.findLast((m) => m.role === 'tutor')!
  await core.handlers.threads.create({ classId: course.id, anchor: { kind: 'message', threadId: side.id, messageId: reply.id, quote: reply.text.slice(0, 10) }, message: 'More?', streamId: sid() })
  const explorable = (await get(course.id)).explorables[0]
  await core.handlers.threads.create({
    classId: course.id,
    anchor: { kind: 'diagram', explorableId: explorable.id, elementId: explorable.spec.elements[0]?.id ?? 'x', label: explorable.spec.elements[0]?.label ?? 'x' },
    message: 'Why this part?',
    streamId: sid()
  })
  await core.handlers.threads.setPinned(course.id, side.id, true)
  await core.handlers.annotations.create(course.id, source, 'highlight')
  await core.handlers.annotations.create(course.id, source, 'note', 'Check this against chapter 2.')
  await core.handlers.notes.save(course.id, { kind: 'note', title: 'My summary', body: '<p>Eigen <b>values</b></p>', format: 'html' })
  await core.handlers.notes.fromThread(course.id, side.id)
  await core.handlers.glossary.propose(course.id, 'Eigenspace', 'All the eigenvectors for one eigenvalue, plus zero, forming a subspace.')
  await core.handlers.intake.autoPlan(course.id, 'Add a part on applications.')
  await until(async () => (await get(course.id)).curriculum!.version > 1)
  await core.handlers.sources.proposeTrusted(course.id, 'eigenvalues')
  expect(withDiagram.messages.some((m) => m.widget?.kind === 'diagram')).toBe(true)

  // A course with no materials: mint suggests trusted sources.
  const bare = await core.handlers.classes.start({ title: 'Photosynthesis', mode: 'course' })
  const bareChat = await core.handlers.chat.send({ classId: bare.id, message: 'How plants make sugar', streamId: sid() })
  const bareAsk = bareChat.messages.find((m) => m.widget?.kind === 'questions')!
  await core.handlers.chat.answer({ classId: bare.id, threadId: bareChat.id, messageId: bareAsk.id, answer: { kind: 'questions', skip: true } })
  await until(async () => widgets(await get(bare.id)).has('sources'))

  // A simple class lists its contents; a quick class writes a course.
  const simple = await core.handlers.classes.start({ title: 'Attention paper', paths: [join(repo, 'tests/fixtures/e2e/eigen.md')], mode: 'simple' })
  await until(async () => (await get(simple.id)).contents)
  const quick = await core.handlers.classes.start({ title: 'Quick', mode: 'quick' })
  await core.handlers.chat.send({ classId: quick.id, message: 'Teach me the basics of probability', streamId: sid(), minutes: 20 })
  await until(async () => (await get(quick.id)).quickCourse?.status === 'ready')

  const all = [...widgets(await get(course.id)), ...widgets(await get(bare.id)), ...widgets(await get(quick.id))]
  expect(new Set(all)).toEqual(new Set(['questions', 'plan', 'lesson', 'quiz', 'code', 'diagram', 'sources', 'course']))
  await core.dispose()

  rmSync(out, { recursive: true, force: true })
  mkdirSync(out, { recursive: true })
  const data = join(dir, 'data')
  cpSync(join(data, 'settings.json'), join(out, 'settings.json'))
  const names: Record<string, string> = { [course.id]: 'course', [bare.id]: 'bare', [simple.id]: 'simple', [quick.id]: 'quick' }
  for (const [id, name] of Object.entries(names)) {
    const from = join(data, 'classes', id)
    const to = join(out, name)
    mkdirSync(join(to, 'state'), { recursive: true })
    cpSync(join(from, 'class.json'), join(to, 'class.json'))
    for (const f of readdirSync(join(from, 'state'))) cpSync(join(from, 'state', f), join(to, 'state', f))
    if (existsSync(join(from, 'sources'))) {
      for (const s of readdirSync(join(from, 'sources'))) {
        mkdirSync(join(to, 'sources', s), { recursive: true })
        cpSync(join(from, 'sources', s, 'doc.json'), join(to, 'sources', s, 'doc.json'))
      }
    }
  }
  // A class made before modes existed has no `mode` in its class.json.
  const older = JSON.parse(readFileSync(join(out, 'simple', 'class.json'), 'utf8'))
  delete older.mode
  mkdirSync(join(out, 'older'), { recursive: true })
  writeFileSync(join(out, 'older', 'class.json'), JSON.stringify(older, null, 2))
})
