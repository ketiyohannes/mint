import { test } from 'vitest'
import { replay } from './replay.mjs'

test('golden answers of the modules that run in Node', () => replay('node'))
