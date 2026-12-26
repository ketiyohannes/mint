// Records the text today's PDF importer reads, page by page, for the PDFKit layer in
// blood/packages/host to match. The importer is src/main/sources/pdf.ts, which reads pages with
// unpdf's extractText; golden.mjs cannot record it, because the unit tests never give it a PDF.
import fs from 'node:fs'
import { createRequire } from 'node:module'
import os from 'node:os'
import path from 'node:path'
import { pathToFileURL } from 'node:url'
import { REPO } from './serialize.mjs'

const usage = () => `usage: node blood/golden/pdf.mjs [--check]

Reads each PDF below with the unpdf mint ships (the one src/main/sources/pdf.ts imports), as
importPdf does: getDocumentProxy, then extractText with mergePages false, then getMeta. Saves,
per file, either its pages and its Title and Author, or the error that opening it threw, to
blood/golden/pdf/answers.json.

--check  Record into a temporary file and fail on any difference from the saved answers.

Needs the repository's npm packages (npm ci --ignore-scripts). Exit: 0 done or no difference,
1 a difference or a failed run, 2 usage.
`

export const FILES = [
  'tests/fixtures/e2e/eigen.pdf',
  'blood/packages/host/fixtures/owner-only.pdf',
  'blood/packages/host/fixtures/locked.pdf',
  'blood/packages/host/fixtures/scan.pdf'
]

const SAVED = path.join(REPO, 'blood/golden/pdf/answers.json')

async function unpdf() {
  const require = createRequire(path.join(REPO, 'package.json'))
  const want = JSON.parse(fs.readFileSync(path.join(REPO, 'package.json'), 'utf8')).dependencies.unpdf
  const entry = require.resolve('unpdf')
  const dir = path.resolve(path.dirname(entry), '..')
  const have = JSON.parse(fs.readFileSync(path.join(dir, 'package.json'), 'utf8')).version
  if (have !== want) throw new Error('unpdf ' + have + ' is installed but package.json pins ' + want + '; run npm ci --ignore-scripts')
  return { version: have, ...(await import(pathToFileURL(entry).href)) }
}

async function read(lib, file) {
  let pdf
  try {
    pdf = await lib.getDocumentProxy(new Uint8Array(fs.readFileSync(path.join(REPO, file))))
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err)
    // The same test importPdf makes to tell a password from a file that is not a PDF.
    return { file, throws: message, password: /password/i.test(message) }
  }
  try {
    const { text } = await lib.extractText(pdf, { mergePages: false })
    let info = {}
    try {
      info = (await lib.getMeta(pdf)).info
    } catch {
      // importPdf goes on without metadata too.
    }
    return { file, pages: text, title: info.Title ?? '', author: info.Author ?? '' }
  } finally {
    await pdf.loadingTask.destroy().catch(() => undefined)
  }
}

async function record() {
  const lib = await unpdf()
  const files = []
  for (const f of FILES) files.push(await read(lib, f))
  return JSON.stringify({ extractor: 'unpdf ' + lib.version + ' extractText, mergePages false', files }, null, 1) + '\n'
}

async function main(argv) {
  if (argv.includes('-h') || argv.includes('--help')) {
    console.log(usage())
    return 0
  }
  const unknown = argv.filter((a) => a !== '--check')
  if (unknown.length) {
    console.error('pdf: unknown argument ' + unknown[0] + '\n' + usage())
    return 2
  }
  const text = await record()
  if (!argv.includes('--check')) {
    fs.mkdirSync(path.dirname(SAVED), { recursive: true })
    fs.writeFileSync(SAVED, text)
    console.log('pdf: wrote ' + path.relative(REPO, SAVED) + ' (' + FILES.length + ' files)')
    return 0
  }
  const tmp = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'mint-pdf-')), 'answers.json')
  fs.writeFileSync(tmp, text)
  const same = fs.existsSync(SAVED) && fs.readFileSync(SAVED, 'utf8') === text
  fs.rmSync(path.dirname(tmp), { recursive: true, force: true })
  console.log(same ? 'pdf --check: no difference' : 'pdf --check: ' + path.relative(REPO, SAVED) + ' differs from what unpdf reads now')
  return same ? 0 : 1
}

main(process.argv.slice(2)).then(
  (code) => process.exit(code),
  (e) => {
    console.error('pdf: ' + e.message)
    process.exit(1)
  }
)
