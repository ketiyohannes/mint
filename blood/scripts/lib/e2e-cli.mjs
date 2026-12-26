// Entry point of blood/scripts/e2e.
import { cli } from './e2e-run.mjs'

await cli(process.argv.slice(2))
