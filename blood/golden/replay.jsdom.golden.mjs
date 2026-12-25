// @vitest-environment jsdom
import { test } from 'vitest'
import { replay } from './replay.mjs'

test('golden answers of the renderer modules, which need a DOM', () => replay('jsdom'))
