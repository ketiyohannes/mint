// The test host as everything after it uses it: the app's own window loop runs in a real window
// that the guard keeps off screen, and a person's clicks and keys drive it.
import { test } from '../../scripts/lib/e2e.mjs'

const PROHIBITED = 2

test('[F-032.3] The test host runs a real window that is never shown', async (t) => {
  const app = await t.launch()
  const hidden = async (when) => {
    const w = await app.windows()
    const blood = w.windows.filter((x) => x.blood)
    t.equal(blood.length, 1, when + ': the app has one window')
    const [main] = blood
    t.ok(main.number > 0, when + ': the window server knows the window (number ' + main.number + ')')
    t.equal(main.content, { w: 960, h: 640 }, when + ': the window has the size the app asked for')
    t.equal(main.visible, false, when + ': the window was never ordered in')
    t.equal(w.onscreen, 0, when + ': no window of the test host is on screen')
    t.equal(w.active, false, when + ': the app is not active')
    t.equal(w.frontmost, false, when + ': the app is not frontmost')
    t.equal(w.policy, PROHIBITED, when + ': the app has no Dock icon and cannot be activated')
    const views = await app.views(main.number)
    const classes = []
    const walk = (v) => (classes.push(v.class), v.children.forEach(walk))
    walk(views.root)
    t.ok(classes.includes('UiMetalView'), when + ': Blood draws into a view of the real window')
  }

  await app.waitFor('the first tour step', () => app.find('Pick what to learn'))
  await hidden('on the first tour step')
  await app.click('Next')
  await app.waitFor('the second tour step', () => app.find('Learn by doing'))
  await app.key('Right')
  await app.waitFor('the third tour step', () => app.find('Keep what sticks'))
  await app.key('Left')
  await app.waitFor('the second tour step again', () => app.find('Learn by doing'))
  await app.key('Right')
  await app.click('Get started')
  await app.waitFor('the ready screen', () => app.find("You're set"))
  await app.click('Start studying')
  await app.waitFor('the study screen', () => app.find('Hide panel'))
  t.ok(await app.find('No class'), 'the study screen shows no class yet')
  await hidden('on the study screen')

  const blocked = (await app.blocked()).calls.map((c) => c.call)
  t.ok(
    blocked.some((c) => c.endsWith(' makeKeyAndOrderFront:]')),
    'the app asked to show its window and the guard stopped it: ' + blocked.join(', ')
  )
  t.equal(await app.quit(), 0, 'the app quits by itself, saving what it holds')
})
