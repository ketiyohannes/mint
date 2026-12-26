// One fixed moment for the recording and the replay: new Date() and Date.now() always give it,
// so times the code under test writes into its state are the same on every run.
export const FIXED = Date.parse('2026-01-05T09:00:00.000Z')

export function fixClock() {
  const Real = globalThis.Date
  if (Real.now() === FIXED) return
  class FixedDate extends Real {
    constructor(...args) {
      if (args.length) super(...args)
      else super(FIXED)
    }
    static now() {
      return FIXED
    }
  }
  globalThis.Date = FixedDate
}
