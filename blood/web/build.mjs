// Bundles every web entry into blood/out/web, the same bytes on every run, and prints each
// file's size and SHA-256. Run: blood/web/build (after npm ci --ignore-scripts in blood/web).
import { createHash } from 'node:crypto'
import fs from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import * as esbuild from 'esbuild'

const WEB = path.dirname(fileURLToPath(import.meta.url))
const OUT = path.resolve(WEB, '../out/web')

// One folder per owner: S07 importer, S05 mathjax, S12 sandbox, S14 editor.
const BUNDLES = [
  { entry: 'importer/entry.js', out: 'importer/importer.js', platform: 'browser' },
  // JavaScriptCore has no DOM and no Node, so MathJax is built for neither.
  { entry: 'mathjax/entry.js', out: 'mathjax/mathjax.js', platform: 'neutral', mainFields: ['module', 'main'] },
  { entry: 'sandbox/diagram.js', out: 'sandbox/diagram.js', platform: 'browser' },
  // Pyodide reaches for Node modules only when it runs under Node, which the web view never is.
  { entry: 'sandbox/python.js', out: 'sandbox/python.js', platform: 'browser', external: ['node:*', 'ws'] },
  { entry: 'editor/code.js', out: 'editor/code.js', platform: 'browser' },
  { entry: 'editor/notes.js', out: 'editor/notes.js', platform: 'browser' }
]
// The Python runtime is loaded by Pyodide itself, file by file, so it is copied as it ships.
const COPIES = ['pyodide.asm.mjs', 'pyodide.asm.wasm', 'python_stdlib.zip', 'pyodide-lock.json'].map((f) => ({ from: 'node_modules/pyodide/' + f, out: 'sandbox/pyodide/' + f }))

// Anything still asking for these at run time would need Node, which no view has.
const NODE_ONLY = /\brequire\(\s*["'](node:)?(fs|path|os|child_process|crypto|http|https|net|tls|zlib|stream|worker_threads)["']\s*\)/

fs.rmSync(OUT, { recursive: true, force: true })
for (const b of BUNDLES) {
  await esbuild.build({
    absWorkingDir: WEB,
    entryPoints: [b.entry],
    outfile: path.join(OUT, b.out),
    bundle: true,
    format: 'iife',
    platform: b.platform,
    mainFields: b.mainFields,
    external: b.external,
    target: 'es2022',
    minify: true,
    charset: 'utf8',
    legalComments: 'eof',
    sourcemap: false,
    define: { 'process.env.NODE_ENV': '"production"' },
    logLevel: 'warning'
  })
  const text = fs.readFileSync(path.join(OUT, b.out), 'utf8')
  const bad = NODE_ONLY.exec(text)
  if (bad) throw new Error(b.out + ' still calls ' + bad[0] + ', so it would need Node at run time')
}
for (const c of COPIES) {
  fs.mkdirSync(path.dirname(path.join(OUT, c.out)), { recursive: true })
  fs.copyFileSync(path.join(WEB, c.from), path.join(OUT, c.out))
}

const rows = [...BUNDLES, ...COPIES].map(({ out }) => {
  const bytes = fs.readFileSync(path.join(OUT, out))
  return { file: out, kib: (bytes.length / 1024).toFixed(1), sha256: createHash('sha256').update(bytes).digest('hex') }
})
const all = createHash('sha256')
for (const r of rows) all.update(r.file + ' ' + r.sha256 + '\n')
for (const r of rows) console.log(r.kib.padStart(10) + ' KiB  ' + r.sha256 + '  ' + r.file)
console.log('web: ' + rows.length + ' files in ' + path.relative(path.resolve(WEB, '../..'), OUT) + ', together ' + all.digest('hex'))
