// Entry point of blood/scripts/perf.
import { cli } from './e2e-run.mjs'
import { main, usage } from './perf-run.mjs'

await cli(process.argv.slice(2), { name: 'perf', help: usage, run: main })
