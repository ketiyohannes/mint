// vitest setupFiles for the recording run. The clock, random numbers and new ids are fixed, so
// any input the code under test makes up is the same on every run and every machine.
import { vi } from 'vitest'
import { fixClock } from './clock.mjs'

fixClock()
let seed = 1
vi.spyOn(Math, 'random').mockImplementation(() => ((seed = (seed * 16807) % 2147483647) - 1) / 2147483646)
vi.doMock('node:crypto', async (importOriginal) => {
  const crypto = await importOriginal()
  let n = 0
  // Ids are cut from the front of a UUID, so the count goes first.
  const randomUUID = () => (++n).toString(16).padStart(8, '0') + '-0000-4000-8000-000000000000'
  return { ...crypto, default: { ...crypto, randomUUID }, randomUUID }
})
