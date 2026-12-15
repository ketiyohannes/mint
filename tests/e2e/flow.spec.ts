import { expect, test, type Page } from '@playwright/test'
import { copyFileSync, mkdirSync, mkdtempSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fixture, launch, type Launched } from './harness'

/** Select `text` inside the first element matching `scope` and fire mouseup, like a learner would. */
async function selectText(page: Page, scope: string, text: string): Promise<void> {
  const ok = await page.evaluate(
    ({ scope, text }) => {
      const roots = Array.from(document.querySelectorAll(scope))
      for (const root of roots) {
        const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT)
        for (let n = walker.nextNode(); n; n = walker.nextNode()) {
          const idx = n.textContent?.indexOf(text) ?? -1
          if (idx < 0) continue
          const range = document.createRange()
          range.setStart(n, idx)
          range.setEnd(n, idx + text.length)
          const sel = window.getSelection()!
          sel.removeAllRanges()
          sel.addRange(range)
          ;(n.parentElement ?? root).dispatchEvent(new MouseEvent('mouseup', { bubbles: true }))
          return true
        }
      }
      return false
    },
    { scope, text }
  )
  expect(ok, `text "${text}" should exist in ${scope}`).toBe(true)
}

let m: Launched

/** Set MINT_SHOTS=<dir> to save a screenshot of each screen for visual review. */
async function shot(page: Page, name: string): Promise<void> {
  if (process.env.MINT_SHOTS) await page.screenshot({ path: `${process.env.MINT_SHOTS}/${name}.png` })
}

test.afterEach(async () => {
  await m?.close()
})

/** Size of a named CSS highlight (the PDF page view paints marks with the CSS Highlight API). */
/** The app shell must never scroll: only the panes do. */
async function expectShellInPlace(page: Page, opts: { sidebar?: boolean } = {}): Promise<void> {
  const shell = ['.app', '.chat-pane .pane-head', '.side-panel .pane-head', ...(opts.sidebar === false ? [] : ['.sidebar'])]
  const tops = await page.evaluate((sels) => sels.map((sel) => Math.round(document.querySelector(sel)?.getBoundingClientRect().top ?? -1)), shell)
  if (tops.some((t) => t !== 0)) {
    const scrolled = await page.evaluate(() =>
      [document.documentElement, document.body, ...Array.from(document.querySelectorAll('*'))]
        .filter((el) => el.scrollTop || el.scrollLeft)
        .map((el) => `${el.tagName}.${(el as HTMLElement).className} ${el.scrollTop},${el.scrollLeft}`)
        .slice(0, 12)
    )
    console.log('SHELL MOVED', tops, scrolled)
  }
  expect(tops).toEqual(shell.map(() => 0))
}

async function highlightCount(page: Page, name: string): Promise<number> {
  return page.evaluate((n) => (CSS as unknown as { highlights?: Map<string, Set<Range>> }).highlights?.get(n)?.size ?? 0, name)
}

/** A folder of materials, like a project folder. */
function materialsFolder(): string {
  const dir = join(mkdtempSync(join(tmpdir(), 'mint-folder-')), 'Linear Algebra')
  mkdirSync(dir)
  copyFileSync(fixture('eigen.pdf'), join(dir, 'eigen.pdf'))
  copyFileSync(fixture('eigen.md'), join(dir, 'notes.md'))
  return dir
}

/** Sends copies to a list on the page instead of the clipboard of whoever runs the test; returns a reader for the list. */
async function captureClipboard(page: Page): Promise<() => Promise<string[]>> {
  await page.evaluate(() => {
    const w = window as unknown as { copied: string[] }
    w.copied = []
    navigator.clipboard.writeText = async (text) => void w.copied.push(text)
  })
  return () => page.evaluate(() => (window as unknown as { copied: string[] }).copied)
}

/** Type into the composer and send. */
async function say(page: Page, text: string): Promise<void> {
  await page.getByTestId('ask-input').last().fill(text)
  await page.getByTestId('ask-send').last().click()
}

test('a learner opens a folder, talks to the tutor, and learns with lessons, quizzes, code, diagrams and the reader', async () => {
  m = await launch({ pick: [materialsFolder()] })
  const { page } = m
  page.on('dialog', (d) => void d.accept())

  // --- Settings: offline Demo harness ---------------------------------------------
  await expect(page.getByTestId('welcome-open-folder')).toBeVisible()
  await page.getByTestId('nav-settings').click()
  await page.getByTestId('provider-demo').click()
  await page.getByTestId('test-provider').click()
  await expect(page.getByTestId('test-result')).toContainText('Demo mode')
  // Updates: the version shows; tests never reach out to GitHub.
  await expect(page.getByTestId('app-version')).toHaveText(/^\d+\.\d+\.\d+/)
  await expect(page.getByTestId('update-status')).toContainText('off during tests')
  await expect(page.getByTestId('update-row')).toHaveCount(0)
  // Appearance sits above the trusted domains, which stay folded until asked for.
  const html = page.locator('html')
  const appearanceHead = page.getByRole('heading', { name: 'Appearance' })
  const domainsHead = page.getByRole('heading', { name: 'Default trusted domains' })
  await expect(appearanceHead).toBeVisible()
  expect((await appearanceHead.boundingBox())!.y).toBeLessThan((await domainsHead.boundingBox())!.y)
  await expect(page.getByTestId('trusted-domains-list')).toHaveCount(0)
  await page.getByTestId('trusted-domains-toggle').click()
  await expect(page.getByTestId('trusted-domains-list')).toBeVisible()
  await page.getByTestId('trusted-domain-input').fill('not a domain')
  await page.getByTestId('trusted-domain-input').press('Enter')
  await expect(page.getByTestId('domain-error')).toContainText('Enter a domain')
  await page.getByTestId('trusted-domain-input').fill('mit.edu')
  await page.getByTestId('trusted-domain-input').press('Enter')
  await expect(page.getByTestId('domain-error')).toContainText('already in the list')
  await page.getByTestId('trusted-domain-input').fill('')
  await page.getByTestId('trusted-domains-toggle').click()
  await expect(page.getByTestId('trusted-domains-list')).toHaveCount(0)
  // Every theme is offered: System, then seven light and seven dark palettes.
  await expect(page.getByTestId('theme-system')).toBeVisible()
  await expect(page.getByTestId('theme-system-status')).toContainText('Follows your system')
  for (const id of ['light', 'paper', 'sepia', 'mint', 'slate', 'rose', 'sand', 'dark', 'midnight', 'espresso', 'nord', 'forest', 'dusk', 'plum']) {
    await expect(page.getByTestId(`theme-${id}`)).toHaveCount(1)
  }
  await expect(page.getByTestId('reset-appearance')).toBeDisabled()
  // System names the OS polarity only while it is the choice: any other theme pins the native one.
  await page.getByTestId('theme-system').click()
  await expect(page.getByTestId('theme-system')).toHaveAttribute('aria-checked', 'true')
  await expect(page.getByTestId('theme-system-status')).toHaveText(/^Follows your system \(currently (Light|Dark)\)\.$/)
  await page.getByTestId('theme-nord').click()
  await expect(page.getByTestId('theme-nord')).toHaveAttribute('aria-checked', 'true')
  await expect(page.getByTestId('theme-system-status')).toHaveText('Follows your system.')
  // Themes, reading fonts, code fonts and text size apply at once.
  await page.getByTestId('theme-sepia').scrollIntoViewIfNeeded()
  for (const [id, mode] of [
    ['sepia', 'light'],
    ['rose', 'light'],
    ['sand', 'light'],
    ['nord', 'dark']
  ] as const) {
    await page.getByTestId(`theme-${id}`).click()
    await expect(html).toHaveAttribute('data-palette', id)
    await expect(html).toHaveAttribute('data-theme', mode)
    await expect(page.getByTestId(`theme-${id}`)).toHaveAttribute('aria-checked', 'true')
  }
  await page.getByTestId('font-newsreader').click()
  await expect(html).toHaveAttribute('data-font', 'newsreader')
  await page.getByTestId('mono-font-jetbrains-mono').click()
  await expect(html).toHaveAttribute('data-mono-font', 'jetbrains-mono')
  await page.getByTestId('font-size-lg').click()
  await expect(html).toHaveAttribute('data-font-size', 'lg')
  await expect(page.getByTestId('appearance-sample')).toBeVisible()
  await shot(page, 'appearance-nord')
  for (const id of ['midnight', 'plum']) {
    await page.getByTestId(`theme-${id}`).click()
    await expect(html).toHaveAttribute('data-palette', id)
    await expect(html).toHaveAttribute('data-theme', 'dark')
  }
  // The choices survive a reload, painted from the start rather than once Settings open.
  // A one-shot watcher, armed through sessionStorage, records every palette the reloaded page ever shows.
  await page.addInitScript(() => {
    try {
      if (sessionStorage.getItem('mint-e2e-watch-palette') !== '1') return
      sessionStorage.removeItem('mint-e2e-watch-palette')
    } catch {
      return
    }
    const w = window as unknown as { __seenPalettes: string[]; __firstPalette: string | null }
    w.__seenPalettes = []
    w.__firstPalette = null
    const record = () => {
      const palette = document.documentElement?.getAttribute('data-palette')
      if (palette && palette !== w.__seenPalettes.at(-1)) w.__seenPalettes.push(palette)
    }
    new MutationObserver(record).observe(document, { subtree: true, childList: true, attributes: true, attributeFilter: ['data-palette'] })
    record()
    document.addEventListener('DOMContentLoaded', () => {
      w.__firstPalette = document.documentElement.getAttribute('data-palette')
    })
  })
  await page.evaluate(() => sessionStorage.setItem('mint-e2e-watch-palette', '1'))
  await page.reload()
  await expect(html).toHaveAttribute('data-palette', 'plum')
  const firstPaint = await page.evaluate(() => {
    const w = window as unknown as { __seenPalettes?: string[]; __firstPalette?: string | null }
    return { first: w.__firstPalette, seen: w.__seenPalettes }
  })
  expect(firstPaint.first).toBe('plum')
  expect(firstPaint.seen).toContain('plum')
  expect(firstPaint.seen).not.toContain('light')
  await expect(html).toHaveAttribute('data-theme', 'dark')
  await expect(html).toHaveAttribute('data-font', 'newsreader')
  await expect(html).toHaveAttribute('data-mono-font', 'jetbrains-mono')
  await expect(html).toHaveAttribute('data-font-size', 'lg')
  await page.getByTestId('nav-settings').click() // a reload starts at home
  await expect(page.getByTestId('theme-plum')).toHaveAttribute('aria-checked', 'true')
  // Reset brings back the defaults, so the remaining flow screenshots stay consistent.
  await page.getByTestId('reset-appearance').click()
  await expect(html).toHaveAttribute('data-palette', 'light')
  await expect(html).toHaveAttribute('data-theme', 'light')
  await expect(html).toHaveAttribute('data-font', 'geist')
  await expect(html).toHaveAttribute('data-mono-font', 'geist-mono')
  await expect(html).toHaveAttribute('data-font-size', 'md')
  await expect(page.getByTestId('reset-appearance')).toBeDisabled()
  // With the sidebar hidden, Settings offers its own way back.
  await expect(page.getByTestId('settings-back')).toHaveCount(0)
  await page.getByTestId('sidebar-collapse').click()
  await expect(page.getByTestId('settings-back')).toBeVisible()
  await page.getByTestId('settings-back').click()
  await expect(page.getByTestId('welcome-open-folder')).toBeVisible()
  await page.getByTestId('sidebar-expand').click()
  await page.getByTestId('nav-settings').click()
  // Every keyboard shortcut is listed, written the way this system writes keys.
  await expect(page.getByTestId('shortcuts')).toContainText('New chat in the open class')
  await expect(page.getByTestId('shortcuts')).toContainText(process.platform === 'darwin' ? '⌘N' : 'Ctrl+N')
  await page.getByTestId('shortcuts').scrollIntoViewIfNeeded()
  await shot(page, 'shortcuts')

  // --- Open a folder: a class, with the prompt in the middle ---------------------------
  await page.getByTestId('open-folder').click()
  await expect(page.getByTestId('sidebar-class')).toContainText('Linear Algebra')
  await expect(page.getByTestId('chat-hero')).toContainText('What do you want to learn?')
  await expect(page.getByTestId('source-tab')).toHaveCount(2, { timeout: 20_000 })
  await expect(page.getByTestId('composer')).toBeVisible()
  // The model picker lives in the prompt box (Demo has no models to choose).
  await expect(page.getByTestId('model-picker')).toContainText('Demo')
  await page.getByTestId('model-picker').click()
  await expect(page.getByTestId('model-menu')).toContainText('Demo mode is scripted and has no models.')
  await page.keyboard.press('Escape')
  await expect(page.getByTestId('model-menu')).toHaveCount(0)
  await shot(page, 'new-class')

  // --- Quick theme switcher in the sidebar: stays open to compare themes --------------------
  await page.getByTestId('quick-theme-trigger').click()
  await expect(page.getByTestId('quick-theme-popover')).toBeVisible()
  await page.getByTestId('quick-theme-dusk').click()
  await expect(page.locator('html')).toHaveAttribute('data-palette', 'dusk')
  await expect(page.locator('html')).toHaveAttribute('data-theme', 'dark')
  await expect(page.getByTestId('quick-theme-popover')).toBeVisible()
  await shot(page, 'workspace-dusk')
  await page.getByTestId('quick-theme-sepia').click()
  await expect(page.locator('html')).toHaveAttribute('data-palette', 'sepia')
  await expect(page.locator('html')).toHaveAttribute('data-theme', 'light')
  await shot(page, 'workspace-sepia')
  // Its foot opens the full appearance settings.
  await page.getByTestId('quick-theme-settings').click()
  await expect(page.getByTestId('quick-theme-popover')).toHaveCount(0)
  await expect(page.getByTestId('reset-appearance')).toBeVisible()
  await expect(page.getByTestId('theme-sepia')).toHaveAttribute('aria-checked', 'true')
  await page.getByTestId('quick-theme-trigger').click()
  await page.getByTestId('quick-theme-light').click()
  await expect(page.locator('html')).toHaveAttribute('data-palette', 'light')
  await expect(page.getByTestId('theme-light')).toHaveAttribute('aria-checked', 'true')
  // First Escape closes only the popover; second Escape leaves Settings back to the class it came from.
  await page.keyboard.press('Escape')
  await expect(page.getByTestId('quick-theme-popover')).toHaveCount(0)
  await expect(page.getByTestId('reset-appearance')).toBeVisible()
  await page.keyboard.press('Escape')
  await expect(page.getByTestId('reset-appearance')).toHaveCount(0)
  await expect(page.getByTestId('sidebar-class')).toHaveAttribute('aria-current', 'page')
  await expect(page.getByTestId('chat-hero')).toContainText('What do you want to learn?')
  await expect(page.getByTestId('source-tab')).toHaveCount(2)
  await expect(page.getByTestId('model-picker')).toContainText('Demo')
  // Moving focus out of the popover ("/" to the prompt box) closes it, so Escape then belongs to the box.
  await page.getByTestId('quick-theme-trigger').click()
  await expect(page.getByTestId('quick-theme-popover')).toBeVisible()
  await page.keyboard.press('/')
  await expect(page.getByTestId('quick-theme-popover')).toHaveCount(0)
  await expect(page.getByTestId('slash-menu')).toBeVisible()
  await page.keyboard.press('Escape')
  await expect(page.getByTestId('slash-menu')).toHaveCount(0)
  await expect(page.getByTestId('chat-hero')).toBeVisible()
  await page.getByTestId('ask-input').last().fill('')

  // --- Intake as questions in the chat (like a coding agent asking before it plans) ------
  await say(page, 'I want to understand eigenvectors well enough for machine learning')
  const questions = page.getByTestId('questions')
  await expect(questions).toBeVisible()
  await expect(page.getByTestId('sidebar-chat')).toHaveCount(1)
  await shot(page, 'intake-questions')
  await questions.press('1') // number keys pick, like a terminal prompt
  await expect(questions.locator('.qw-tab.on')).toContainText('Background')
  await page.getByTestId('question-option').nth(1).click()
  await expect(questions.locator('.qw-tab.on')).toContainText('Style')
  await page.getByTestId('question-option').nth(1).click()
  await page.getByTestId('question-other').fill('Short sessions on my commute')
  await page.getByTestId('questions-submit').click()
  await expect(page.getByTestId('questions-done')).toContainText('Short sessions on my commute')
  await expect(page.getByTestId('plan-widget')).toBeVisible({ timeout: 20_000 })
  await shot(page, 'plan')

  // --- Chat with the tutor: a full explanation (the Teach style), follow-up side chat ------------
  await say(page, 'Why does an eigenvector keep its direction?')
  await expect(page.getByTestId('tutor-message').last()).toContainText('full explanation', { timeout: 15_000 })
  await expect(page.getByTestId('more-help')).toHaveCount(0) // the help ladder is the Coach style's
  // Copy gives the reply without the tutor's own markup for citations and offers.
  const copied = await captureClipboard(page)
  await page.getByTestId('copy-reply').last().click()
  await expect(page.getByTestId('copy-reply').last()).toHaveAttribute('title', 'Copied')
  expect((await copied()).at(-1)).toContain('full explanation')
  expect((await copied()).at(-1)).not.toContain('[[')
  // An unsent message survives a reload; Up in an empty box brings back the last one sent.
  await page.getByTestId('ask-input').last().fill('half a thought')
  await page.reload()
  await expect(page.getByTestId('ask-input').last()).toHaveValue('half a thought')
  await page.getByTestId('ask-input').last().fill('')
  await page.getByTestId('ask-input').last().press('ArrowUp')
  await expect(page.getByTestId('ask-input').last()).toHaveValue('Why does an eigenvector keep its direction?')
  await page.getByTestId('ask-input').last().fill('')
  await selectText(page, '[data-testid=chat-body] [data-testid=tutor-message]', 'full explanation')
  await page.getByTestId('ask-followup').click()
  const side = page.getByTestId('ask-popover')
  await expect(side).toContainText('Follow-up on a reply')
  await side.getByTestId('ask-input').fill('What does that mean?')
  await side.getByTestId('ask-send').click()
  await expect(side.getByTestId('tutor-message').first()).toBeVisible()
  // Expand grows the side chat into a big window, with the conversation intact, and shrinks it back.
  const small = (await side.boundingBox())!
  await side.getByTestId('popover-expand').click()
  await expect(side).toHaveClass(/expanded/)
  const big = (await side.boundingBox())!
  expect(big.width).toBeGreaterThan(small.width + 200)
  expect(big.height).toBeGreaterThan(small.height)
  expect(big.x + big.width).toBeLessThanOrEqual(page.viewportSize()?.width ?? 1440)
  expect(big.y + big.height).toBeLessThanOrEqual(page.viewportSize()?.height ?? 900)
  await expect(side.getByTestId('tutor-message').first()).toBeVisible()
  await shot(page, 'side-chat-expanded')
  await side.getByTestId('popover-expand').click()
  await expect(side).not.toHaveClass(/expanded/)
  expect((await side.boundingBox())!.width).toBeCloseTo(small.width, 0)
  await page.keyboard.press('Escape')
  await expect(side).toHaveCount(0)

  // --- Tools from the composer: slash commands and the actions menu ---------------------
  await page.getByTestId('ask-input').last().fill('/qu')
  await expect(page.getByTestId('slash-menu')).toContainText('/quiz')
  await page.getByTestId('ask-input').last().press('Enter') // completes "/quiz "
  await expect(page.getByTestId('ask-input').last()).toHaveValue('/quiz ')
  await page.getByTestId('ask-input').last().press('Enter')
  const quiz = page.getByTestId('quiz').last()
  await expect(quiz).toBeVisible()
  const options = quiz.getByTestId('quiz-option')
  await options.nth(1).click()
  await options.nth(6).click()
  await options.nth(8).click()
  await quiz.getByTestId('quiz-submit').click()
  await expect(quiz.getByTestId('quiz-score')).toHaveText('3/3')
  await expect(quiz.locator('.katex').first()).toBeVisible() // LaTeX in options

  await page.getByTestId('composer-actions').last().click()
  await page.getByTestId('action-code').click()
  const code = page.getByTestId('code-widget').last()
  await expect(code).toBeVisible()
  await code.getByTestId('code-run').click()
  await expect(code.getByTestId('code-output')).toContainText('1/3 tests passing', { timeout: 20_000 })
  // The exercise opens into a window over the app, for more room to write in: the caret is in the code.
  const chatEditorHeight = (await code.getByTestId('code-editor').boundingBox())!.height
  await code.getByTestId('code-expand').click()
  const codeWindow = page.getByTestId('code-window')
  await expect(codeWindow.getByTestId('code-widget')).toBeVisible()
  await expect(codeWindow.getByTestId('code-output')).toContainText('1/3 tests passing') // the results came along
  await expect(codeWindow.locator('.cm-content')).toBeFocused()
  expect((await codeWindow.getByTestId('code-editor').boundingBox())!.height).toBeGreaterThan(chatEditorHeight)
  await page.keyboard.press('ControlOrMeta+A')
  // insertText, like a paste: the editor auto-closes brackets while typing.
  await page.keyboard.insertText('function scale(v, k) {\n  return v.map((x) => x * k)\n}\n')
  await page.keyboard.press('ControlOrMeta+Enter') // runs the tests from the editor
  await expect(codeWindow.getByTestId('code-output')).toContainText('3/3 tests passing')
  await expect(page.getByTestId('code-window-backdrop')).toHaveCSS('opacity', '1') // faded in
  await shot(page, 'code-window')
  // Escape puts it back in the chat. It is the same editor, not a copy: the code, the caret and the undo history are kept.
  await page.keyboard.press('Escape')
  await expect(codeWindow).toHaveCount(0)
  await expect(page.getByTestId('code-widget')).toHaveCount(1)
  await expect(code.locator('.cm-content')).toBeFocused()
  await expect(code.locator('.cm-content')).toContainText('return v.map')
  await page.keyboard.press('ControlOrMeta+Z')
  await expect(code.locator('.cm-content')).not.toContainText('return v.map')
  await page.keyboard.press(process.platform === 'win32' ? 'Control+Y' : 'ControlOrMeta+Shift+Z') // redo, as each system writes it
  await expect(code.locator('.cm-content')).toContainText('return v.map')
  await page.keyboard.press('ArrowRight') // redo left the code selected
  // The shortcut opens it from the editor; submitting from the window goes back to the chat, where the review arrives.
  await page.keyboard.press('ControlOrMeta+Shift+E')
  await expect(codeWindow.locator('.cm-content')).toBeFocused()
  await codeWindow.getByTestId('code-submit').click()
  await expect(codeWindow).toHaveCount(0)
  await expect(page.getByTestId('tutor-message').last()).toContainText('All 3 tests pass', { timeout: 15_000 })
  await shot(page, 'code')

  await say(page, '/diagram how a matrix stretches a vector')
  const diagram = page.getByTestId('diagram-widget').last()
  await expect(diagram).toBeVisible()
  await expect(diagram.frameLocator('iframe').locator('canvas').first()).toBeVisible({ timeout: 20_000 })
  await diagram.getByRole('button', { name: 'Origin' }).click()
  await expect(page.getByTestId('ask-popover')).toContainText('Diagram')
  await page.getByTestId('ask-popover').getByTestId('ask-input').fill('What is this point?')
  await page.getByTestId('ask-popover').getByTestId('ask-send').click()
  await expect(page.getByTestId('ask-popover').getByTestId('tutor-message').first()).toBeVisible()
  await page.keyboard.press('Escape')
  await shot(page, 'diagram')
  // Far up a long chat, a pill jumps back to the latest reply.
  await page.getByTestId('chat-body').evaluate((el) => el.scrollTo({ top: 0 }))
  await page.getByTestId('jump-latest').click()
  await expect(page.getByTestId('jump-latest')).toHaveCount(0)
  await expectShellInPlace(page)

  // --- Reader: the original PDF in the Sources tab ----------------------------------------
  await page.getByTestId('source-tab').filter({ hasText: 'Eigenvectors' }).first().click()
  if (!(await page.getByTestId('pdf-view').count())) await page.getByTestId('source-tab').nth(1).click()
  await expect(page.getByTestId('pdf-view')).toBeVisible()
  await expect(page.locator('.pdf-page[data-page="1"] .textLayer span').first()).toBeAttached({ timeout: 20_000 })
  // Dark pages: the paper inverts, the selectable text layer and highlights do not.
  await page.getByTestId('pdf-dark').click()
  await expect(page.getByTestId('pdf-view')).toHaveClass(/dark/)
  await expect(page.locator('.pdf-page canvas').first()).toHaveCSS('filter', /invert/)
  await shot(page, 'pdf-dark')
  await page.getByTestId('pdf-dark').click()
  await expect(page.getByTestId('pdf-view')).not.toHaveClass(/dark/)
  // The bar shows the page in view; typing a number goes there.
  await expect(page.getByTestId('pdf-page')).toHaveText('1 / 2')
  await page.getByTestId('pdf-page').click()
  await page.getByTestId('pdf-page-input').fill('2')
  await page.getByTestId('pdf-page-input').press('Enter')
  await expect(page.getByTestId('pdf-page')).toHaveText('2 / 2')
  await page.getByTestId('pdf-page').click()
  await page.getByTestId('pdf-page-input').fill('1')
  await page.getByTestId('pdf-page-input').press('Enter')
  await expect(page.getByTestId('pdf-page')).toHaveText('1 / 2')
  // Zoom: buttons step it, the level resets to fit width, and Ctrl + scroll (a trackpad pinch) zooms the pages.
  const pageWidth = async () => (await page.locator('.pdf-page[data-page="1"]').boundingBox())!.width
  const fit = await pageWidth()
  await page.getByTestId('pdf-zoom-in').click()
  await expect(page.getByTestId('pdf-zoom-level')).toHaveText('125%')
  await expect.poll(pageWidth).toBeCloseTo(fit * 1.25, -1)
  await page.getByTestId('pdf-zoom-in').click()
  await expect(page.getByTestId('pdf-zoom-level')).toHaveText('150%')
  const scroller = page.getByTestId('pdf-view')
  expect(await scroller.evaluate((el) => el.scrollWidth > el.clientWidth)).toBe(true) // wider than the column: scrolls sideways
  await shot(page, 'pdf-zoom')
  await page.getByTestId('pdf-zoom-level').click()
  await expect(page.getByTestId('pdf-zoom-level')).toHaveText('100%')
  await page.getByTestId('pdf-zoom-out').click()
  await expect(page.getByTestId('pdf-zoom-level')).toHaveText('80%')
  await expect.poll(pageWidth).toBeCloseTo(fit * 0.8, -1)
  const view = (await scroller.boundingBox())!
  await page.mouse.move(view.x + view.width / 2, view.y + view.height / 2)
  await page.keyboard.down('Control')
  await page.mouse.wheel(0, -40)
  await page.keyboard.up('Control')
  await expect.poll(async () => Number((await page.getByTestId('pdf-zoom-level').innerText()).replace('%', ''))).toBeGreaterThan(80)
  await page.getByTestId('pdf-zoom-level').click()
  await expect.poll(pageWidth).toBeCloseTo(fit, -1)
  await expect(page.locator('.pdf-page[data-page="1"] .textLayer span').first()).toBeAttached()
  await selectText(page, '[data-testid=pdf-view] .textLayer', 'a typical vector ends up pointing somewhere new')
  await page.getByTestId('sel-ask').click()
  const pop = page.getByTestId('ask-popover')
  await pop.getByTestId('ask-input').fill('Why do most vectors change direction?')
  await pop.getByTestId('ask-send').click()
  await expect(pop.locator('.cite-chip').first()).toBeVisible()
  await expect.poll(() => highlightCount(page, 'mint-thread')).toBeGreaterThan(0)
  await expect(pop.getByTestId('tutor-message').last()).toContainText('full explanation')
  await expect(pop.getByTestId('rung-bar')).toHaveCount(0)
  await pop.locator('.cite-chip').first().click()
  await expect.poll(async () => (await highlightCount(page, 'mint-flash')) + (await page.locator('.block.flash, mark.hl.flash-quote').count())).toBeGreaterThan(0)
  await page.getByTestId('popover-minimize').click()
  await expect(page.getByTestId('pin-thread').first()).toBeVisible()
  await selectText(page, '[data-testid=pdf-view] .textLayer', 'The whole idea fits in one equation')
  await page.getByTestId('sel-highlight').click()
  await expect.poll(() => highlightCount(page, 'mint-hl')).toBeGreaterThan(0)
  await selectText(page, '[data-testid=pdf-view] .textLayer', 'These special vectors are called eigenvectors')
  await page.getByTestId('sel-note').click()
  await page.getByTestId('note-input').fill('Eigenvectors: directions the matrix only stretches.')
  await page.getByTestId('note-save').click()
  await expect(page.getByTestId('pin-note').first()).toBeVisible()
  await shot(page, 'reader')

  // Chat about a highlighted passage in the main chat, not only in a side chat.
  await selectText(page, '[data-testid=pdf-view] .textLayer', 'they stay on the')
  await page.getByTestId('sel-chat').click()
  await expect(page.getByTestId('composer-quote')).toContainText('they stay on the')
  await expect(page.getByTestId('composer-quote')).toContainText('Eigenvectors')
  await shot(page, 'quote')
  const tutorReplies = await page.getByTestId('tutor-message').count()
  await say(page, 'What does staying on the line mean here?')
  const quoted = page.getByTestId('user-message').last()
  await expect(quoted.locator('.user-quote')).toContainText('they stay on the')
  await expect(quoted).toContainText('What does staying on the line mean here?')
  await expect(page.getByTestId('composer-quote')).toHaveCount(0)
  await expect(page.getByTestId('tutor-message')).toHaveCount(tutorReplies + 1)

  await page.getByTestId('view-text').click()
  await expect(page.getByTestId('reader')).toContainText('Vectors that keep their direction')
  await selectText(page, '[data-testid=reader]', 'eigenvalue')
  await page.getByTestId('sel-term').click()
  await page.getByTestId('term-definition').fill('The number that says how much an eigenvector is stretched or shrunk by the matrix.')
  await page.getByTestId('term-submit').click()
  await expect(page.getByTestId('term-popover')).toContainText('matches your materials')

  // Search a passage on the web, in the Browser tab.
  await selectText(page, '[data-testid=reader]', 'characteristic equation')
  await page.getByTestId('sel-search').click()
  await expect(page.getByTestId('tab-browser')).toHaveAttribute('aria-selected', 'true')
  await expect(page.getByTestId('browser-address')).toHaveValue(/google\.com\/search\?q=characteristic/)

  // --- The open lesson docks over whichever chat is showing ------------------------------------
  const chatsBefore = await page.getByTestId('sidebar-chat').count()
  await page.getByTestId('tab-lessons').click()
  await page.getByTestId('start-session').click()
  const dock = page.getByTestId('lesson-dock')
  await expect(dock.getByTestId('brief')).toBeVisible()
  // It starts in the chat that was showing, which keeps a pointer; the first reading opens in the panel.
  await expect(page.getByTestId('sidebar-chat')).toHaveCount(chatsBefore)
  await expect(page.getByTestId('lesson-widget').last()).toContainText('checks passed')
  await expect(page.getByTestId('tab-study')).toHaveCount(0)
  await expect(page.getByTestId('tab-sources')).toHaveAttribute('aria-selected', 'true')
  await expect(dock.getByTestId('lesson-dock-where')).toHaveText('Brief · 1 of 6')
  // Study depth (Settings) sets how many checks a lesson has; the open lesson changes at once.
  await page.getByTestId('nav-settings').click()
  await page.getByTestId('depth-quick').click()
  await expect(page.getByTestId('depth-hint')).toContainText('Brief → Read → Explain → Wrap up')
  await page.getByTestId('depth-hint').scrollIntoViewIfNeeded()
  await shot(page, 'study-depth')
  await page.keyboard.press('Escape')
  await expect(dock.getByTestId('lesson-dock-where')).toHaveText('Brief · 1 of 4')
  await expect(dock.getByTestId('phase-explain')).toBeVisible()
  await expect(dock.getByTestId('phase-apply')).toHaveCount(0)
  await expect(dock.getByTestId('phase-distinguish')).toHaveCount(0)
  await page.getByTestId('nav-settings').click()
  await page.getByTestId('depth-thorough').click()
  await page.keyboard.press('Escape')
  await expect(dock.getByTestId('lesson-dock-where')).toHaveText('Brief · 1 of 6')
  await expect(dock.getByTestId('phase-distinguish')).toBeVisible()
  // Formulas render the same way in the brief as in the chat (one renderer everywhere).
  await expect(dock.getByTestId('brief').locator('.katex').first()).toBeVisible()
  // The chat scrolls behind the dock: its top padding clears the dock's height.
  const clearance = await page.evaluate(() => {
    const body = document.querySelector<HTMLElement>('[data-testid=chat-body]')!
    return parseFloat(getComputedStyle(body).paddingTop) - document.querySelector<HTMLElement>('[data-testid=lesson-dock]')!.offsetHeight
  })
  expect(clearance).toBeGreaterThan(0)
  await shot(page, 'brief')
  await dock.getByTestId('phase-next').click()
  await expect(dock.getByTestId('phase-read')).toHaveClass(/active/)
  await dock.getByTestId('phase-next').click()
  await expect(dock.getByTestId('check-prompt').locator('.katex').first()).toBeVisible() // and in the explain check
  await dock.getByTestId('check-answer').fill('A direction the matrix only stretches')

  // A brand-new chat shows the same lesson, with the unsent answer, and its tutor sees both.
  await page.getByTestId('sidebar-class').hover()
  await page.getByTestId('new-chat').click()
  await expect(page.getByTestId('chat-hero')).toBeVisible()
  await expect(dock.getByTestId('check-answer')).toHaveValue('A direction the matrix only stretches')
  await say(page, 'Is my answer on track?')
  await expect(page.getByTestId('tutor-message').last()).toContainText('you are on the Explain step')
  await expect(page.getByTestId('tutor-message').last()).toContainText('starts "A direction the matrix only stretches"')

  // It folds to one bar (button, ⌘L / Ctrl+L, or a double-click on its handle) and keeps the answer.
  await dock.getByTestId('lesson-dock-fold').click()
  await expect(dock.getByTestId('lesson-dock-body')).toBeHidden()
  await expect(dock).toContainText('draft kept')
  await expect(dock.getByTestId('lesson-dock-where')).toHaveText('Explain · 3 of 6')
  expect((await dock.boundingBox())!.height).toBeLessThan(50)
  await shot(page, 'lesson-folded')
  await page.keyboard.press('ControlOrMeta+L')
  await expect(dock.getByTestId('check-answer')).toHaveValue('A direction the matrix only stretches')
  await dock.getByTestId('lesson-dock-grip').dblclick()
  await expect(dock.getByTestId('lesson-dock-body')).toBeHidden()
  await page.reload()
  await expect(dock).toBeVisible()
  await expect(dock.getByTestId('lesson-dock-body')).toBeHidden() // folded stays folded
  await dock.locator('.lesson-dock-bar').click()
  await expect(dock.getByTestId('lesson-dock-body')).toBeVisible()

  // Dragging its bar lifts it anywhere over the chat, which then reserves no room for it; the place
  // survives a reload, and dropping it back at the top (or the pin) docks it again.
  const dragBar = async (toX: number, toY: number) => {
    const bar = (await dock.getByTestId('lesson-dock-bar').boundingBox())!
    await page.mouse.move(bar.x + 60, bar.y + bar.height / 2)
    await page.mouse.down()
    await page.mouse.move(toX, toY, { steps: 12 })
    await page.mouse.up()
  }
  const chatPadding = () => page.evaluate(() => parseFloat(getComputedStyle(document.querySelector('[data-testid=chat-body]')!).paddingTop))
  const pane = (await page.getByTestId('chat-pane').boundingBox())!
  await dragBar(pane.x + pane.width - 220, pane.y + pane.height / 2)
  await expect(dock).toHaveClass(/floating/)
  await expect(dock.getByTestId('lesson-dock-body')).toBeVisible() // a drag is not a click
  const floated = (await dock.boundingBox())!
  expect(floated.width).toBeLessThanOrEqual(480)
  expect(floated.y).toBeGreaterThan(pane.y + 52) // never over the pane head's window-drag region
  expect(floated.x + floated.width).toBeLessThanOrEqual(pane.x + pane.width)
  expect(floated.y + floated.height).toBeLessThanOrEqual(pane.y + pane.height)
  expect(await chatPadding()).toBeLessThan(40)
  await shot(page, 'lesson-floating')
  const edge = (await dock.getByTestId('lesson-dock-side').boundingBox())!
  await page.mouse.move(edge.x + edge.width / 2, edge.y + edge.height / 2)
  await page.mouse.down()
  await page.mouse.move(edge.x - 80, edge.y + edge.height / 2, { steps: 6 })
  await page.mouse.up()
  expect((await dock.boundingBox())!.width).toBeLessThan(floated.width - 60)
  await page.reload()
  await expect(dock).toHaveClass(/floating/)
  await expect(dock.getByTestId('check-prompt')).toBeVisible()
  await dragBar(pane.x + pane.width / 2, pane.y + 70)
  await expect(dock).not.toHaveClass(/floating/)
  await expect(dock.getByTestId('lesson-dock-pin')).toHaveCount(0)
  expect(await chatPadding()).toBeGreaterThan((await dock.boundingBox())!.height)
  await dragBar(pane.x + pane.width / 2, pane.y + pane.height / 2)
  await dock.getByTestId('lesson-dock-pin').click()
  await expect(dock).not.toHaveClass(/floating/)

  // Closing takes it off the chats; Resume brings it back where you are.
  const chatTitle = await page.getByTestId('chat-title').textContent()
  await dock.getByTestId('lesson-dock-close').click()
  await expect(dock).toHaveCount(0)
  await page.getByTestId('tab-lessons').click()
  await page.getByTestId('resume-session').click()
  await expect(dock.getByTestId('check-prompt')).toBeVisible()
  await expect(page.getByTestId('chat-title')).toHaveText(chatTitle!)

  // A retry builds on the earlier try: the answer stays in the box to revise, and the judge reads both.
  const firstTry = 'An eigenvector is a direction the matrix only stretches, never turns.'
  await dock.getByTestId('check-answer').fill(firstTry)
  await dock.getByTestId('check-submit').click()
  await expect(dock.getByTestId('verdict').last()).toContainText('Almost')
  await expect(dock.getByTestId('check-answer')).toHaveValue(firstTry)
  // On a short window the answer box and the chat box stay low: they use the width, not the height.
  await page.setViewportSize({ width: 1040, height: 680 })
  await page.getByTestId('ask-input').first().fill('line\n'.repeat(30))
  await expect.poll(async () => (await dock.getByTestId('check-answer').boundingBox())?.height ?? 999).toBeLessThanOrEqual(70)
  await expect.poll(async () => (await page.getByTestId('ask-input').first().boundingBox())?.height ?? 999).toBeLessThanOrEqual(160)
  expect(await dock.getByTestId('check-answer').evaluate((el) => getComputedStyle(el).resize)).toBe('none')
  // The panel gives way to the chat, and the PDF refits its narrower column.
  expect((await page.getByTestId('chat-pane').boundingBox())!.width).toBeGreaterThanOrEqual(420)
  await expect.poll(async () => (await page.locator('.pdf-page[data-page="1"]').boundingBox())!.width).toBeLessThan((await page.getByTestId('panel').boundingBox())!.width)
  await shot(page, 'small-window-boxes')
  await page.getByTestId('ask-input').first().fill('')
  await page.setViewportSize({ width: 1440, height: 920 })
  // After a first try the readings are one click away, and ⌘/Ctrl+Enter checks the answer.
  await expect(dock.getByTestId('check-reading').first()).toBeVisible()
  await shot(page, 'check-retry')
  await dock.getByTestId('check-answer').fill('Adding the reason: how much it stretches is the eigenvalue, so A x equals lambda x.')
  await dock.getByTestId('check-answer').press('ControlOrMeta+Enter')
  await expect(dock.getByTestId('verdict')).toHaveCount(2)
  await expect(dock.getByTestId('verdict').last()).toContainText('Pass')
  await expect(dock.getByTestId('verdict').last()).toContainText('Building on your earlier try')
  await expect(dock.getByTestId('check-answer')).toHaveCount(0)
  await dock.getByTestId('phase-next').click()
  await expect(dock.getByTestId('phase-apply')).toHaveClass(/active/)

  // --- Wider, and into windows of their own ---------------------------------------------------
  // The docked lesson's sides set its width (it stays centred); a double-click puts it back.
  const dockedWidth = (await dock.boundingBox())!.width
  const dockSide = (await dock.getByTestId('lesson-dock-side').boundingBox())!
  // The edge that drags the width is clear of the scrolling body, so its scroll bar is never in the way.
  const dockBody = (await dock.getByTestId('lesson-dock-body').boundingBox())!
  expect(dockSide.x).toBeGreaterThanOrEqual(dockBody.x + dockBody.width)
  expect(dockSide.width).toBeGreaterThanOrEqual(6)
  // Scroll bars are a thin thumb on every system, and the lesson keeps room for its own so the text never shifts.
  expect(await dock.getByTestId('lesson-dock-body').evaluate((el) => (el as HTMLElement).offsetWidth - el.clientWidth)).toBe(6)
  await page.mouse.move(dockSide.x + dockSide.width / 2, dockSide.y + dockSide.height / 2)
  await page.mouse.down()
  await page.mouse.move(dockSide.x - 100, dockSide.y + dockSide.height / 2, { steps: 6 })
  await page.mouse.up()
  expect((await dock.boundingBox())!.width).toBeLessThan(dockedWidth - 150)
  await dock.getByTestId('lesson-dock-side').dblclick()
  await expect.poll(async () => (await dock.boundingBox())!.width).toBe(dockedWidth)

  // The lesson moves into its own window with the answer being written, and the dock leaves the chat.
  await dock.getByTestId('check-answer').fill('half an answer')
  const [lessonWindow] = await Promise.all([m.app.waitForEvent('window'), dock.getByTestId('lesson-dock-popout').click()])
  await expect(lessonWindow.getByTestId('lesson-window-where')).toHaveText('Apply · 4 of 6')
  await expect(lessonWindow.getByTestId('check-answer')).toHaveValue('half an answer')
  await expect(lessonWindow).toHaveTitle('Linear Algebra · Lesson')
  await expect(dock).toHaveCount(0)
  // A reading asked for there opens in the panel, in the main window.
  await page.getByTestId('tab-notes').click()
  await lessonWindow.getByTestId('check-reading').first().click()
  await expect(page.getByTestId('tab-sources')).toHaveAttribute('aria-selected', 'true')

  // The panel moves into its own window too; the chat takes the whole main window.
  const [panelWindow] = await Promise.all([m.app.waitForEvent('window'), page.getByTestId('panel-popout').click()])
  await expect(panelWindow.getByTestId('source-tab')).toHaveCount(2)
  await expect(page.getByTestId('panel')).toHaveCount(0)
  await expect(page.getByTestId('toggle-panel')).toHaveAttribute('title', /Bring the panel back/)
  // Now the lesson's reading opens in the panel's window, and a passage picked there goes to the chat in the main one.
  await panelWindow.getByTestId('tab-notes').click()
  await lessonWindow.getByTestId('check-reading').first().click()
  await expect(panelWindow.getByTestId('tab-sources')).toHaveAttribute('aria-selected', 'true')
  await expect(panelWindow.locator('.pdf-page[data-page="1"] .textLayer span').first()).toBeAttached({ timeout: 20_000 })
  await selectText(panelWindow, '[data-testid=pdf-view] .textLayer', 'they stay on the')
  await panelWindow.getByTestId('sel-chat').click()
  await expect(page.getByTestId('composer-quote')).toContainText('they stay on the')
  await shot(lessonWindow, 'lesson-window')
  await shot(panelWindow, 'panel-window')
  await shot(page, 'main-without-panel')
  // A theme picked in the main window repaints the panel's window at once.
  await page.getByTestId('quick-theme-trigger').click()
  await page.getByTestId('quick-theme-nord').click()
  for (const w of [page, panelWindow]) {
    await expect(w.locator('html')).toHaveAttribute('data-palette', 'nord')
    await expect(w.locator('html')).toHaveAttribute('data-theme', 'dark')
  }
  await shot(panelWindow, 'panel-window-nord')
  await page.getByTestId('quick-theme-light').click()
  for (const w of [page, panelWindow]) {
    await expect(w.locator('html')).toHaveAttribute('data-palette', 'light')
    await expect(w.locator('html')).toHaveAttribute('data-theme', 'light')
  }
  await page.keyboard.press('Escape')
  await expect(page.getByTestId('quick-theme-popover')).toHaveCount(0)
  await page.getByTestId('composer-quote').getByRole('button').click()
  await expect(page.getByTestId('composer-quote')).toHaveCount(0)
  // An answer written in the lesson's window is the one the dock shows when the lesson comes back.
  await lessonWindow.getByTestId('check-answer').fill('written in the window')
  // The button closes the window it is in, so the click may not live to report back: the window closing is the proof.
  await Promise.all([
    lessonWindow.waitForEvent('close'),
    lessonWindow
      .getByTestId('lesson-window-dock')
      .click()
      .catch(() => undefined)
  ])
  await expect(dock.getByTestId('check-answer')).toHaveValue('written in the window')
  // The panel comes back from the main window's own button.
  await Promise.all([panelWindow.waitForEvent('close'), page.getByTestId('toggle-panel').click()])
  await expect(page.getByTestId('panel')).toBeVisible()
  await expect(page.getByTestId('panel-popout')).toBeVisible()

  const long = 'An eigenvector is a direction the matrix does not rotate: multiplying it by the matrix only scales it, and the scale factor is the eigenvalue, so A x equals lambda x for that vector.'

  // --- Code in an answer -------------------------------------------------------------------------
  // "Code" adds a block under the text, in any of the languages, coloured as it is typed.
  await dock.getByTestId('check-answer').fill(long)
  await dock.getByTestId('answer-add-code').click()
  const codeBlocks = dock.getByTestId('answer-code')
  await expect(codeBlocks).toHaveCount(1)
  await expect(dock.getByTestId('check-answer')).toHaveValue(long)
  await expect(codeBlocks.locator('.cm-content')).toBeFocused() // the new block takes the caret
  await codeBlocks.getByTestId('answer-code-lang').selectOption('zig')
  await codeBlocks.locator('.cm-content').click()
  await page.keyboard.type('const std = @import("std");')
  await expect(codeBlocks.locator('.cm-content .tok-keyword')).toHaveText('const')
  await expect(codeBlocks.locator('.cm-content .tok-string')).toHaveText('"std"')
  // A block opens into the larger editor too, with the question above the code; "Done" and a click beside the window put it back.
  await codeBlocks.getByTestId('answer-code-expand').click()
  const answerWindow = page.getByTestId('code-window')
  await expect(answerWindow.getByTestId('answer-code-question')).not.toBeEmpty()
  await expect(answerWindow.locator('.cm-content')).toBeFocused()
  await expect(answerWindow.getByTestId('answer-code-lang')).toHaveValue('zig')
  await expect(answerWindow.getByTestId('answer-code-remove')).toHaveCount(0)
  await page.keyboard.type(' // more room')
  // The window fills with the editor, down to the way back.
  const windowBox = (await answerWindow.boundingBox())!
  const editorBox = (await answerWindow.getByTestId('answer-code-editor').boundingBox())!
  expect(editorBox.height).toBeGreaterThan(windowBox.height * 0.6)
  await expect(page.getByTestId('code-window-backdrop')).toHaveCSS('opacity', '1') // faded in
  await shot(page, 'answer-code-window')
  await answerWindow.getByTestId('answer-code-done').click()
  await expect(answerWindow).toHaveCount(0)
  await expect(codeBlocks.locator('.cm-content')).toHaveText('const std = @import("std"); // more room')
  await expect(codeBlocks.locator('.cm-content')).toBeFocused()
  await codeBlocks.getByTestId('answer-code-expand').click()
  await expect(answerWindow).toBeVisible()
  await page.getByTestId('code-window-backdrop').click({ position: { x: 6, y: 6 } })
  await expect(answerWindow).toHaveCount(0)
  await expect(codeBlocks).toHaveCount(1)
  // More text goes below it; a fence typed on its own line, then Enter, starts a block in that language.
  await dock.getByTestId('answer-add-text').click()
  await expect(dock.getByTestId('check-answer').nth(1)).toBeFocused()
  await page.keyboard.type('And in Rust:\n```rust\n')
  await expect(codeBlocks).toHaveCount(2)
  await expect(dock.getByTestId('check-answer').nth(1)).toHaveValue('And in Rust:')
  await expect(codeBlocks.nth(1).getByTestId('answer-code-lang')).toHaveValue('rust')
  await page.keyboard.type('fn main() {}')
  await expect(codeBlocks.nth(1).locator('.cm-content .tok-keyword')).toHaveText('fn')
  // A block can be taken out again; the next one starts in the language picked last.
  await dock.getByTestId('answer-add-code').click()
  await expect(codeBlocks.nth(2).getByTestId('answer-code-lang')).toHaveValue('zig')
  await codeBlocks.nth(2).getByTestId('answer-code-remove').click()
  await expect(codeBlocks).toHaveCount(2)
  // The buttons that add text and code share the line of the button that checks the answer.
  const checkButton = (await dock.getByTestId('check-submit').boundingBox())!
  for (const id of ['answer-add-text', 'answer-add-code']) {
    const add = (await dock.getByTestId(id).boundingBox())!
    expect(Math.abs(add.y + add.height / 2 - (checkButton.y + checkButton.height / 2))).toBeLessThan(4)
  }
  // In a short window the code stays compact: the editor scrolls inside itself.
  expect((await codeBlocks.first().boundingBox())!.height).toBeLessThanOrEqual(380)
  await shot(page, 'answer-code')
  // The whole answer, code and all, is kept while the lesson is off screen.
  await dock.getByTestId('lesson-dock-close').click()
  await expect(dock).toHaveCount(0)
  await page.getByTestId('tab-lessons').click()
  await page.getByTestId('resume-session').click()
  await expect(codeBlocks).toHaveCount(2)
  await expect(codeBlocks.first().getByTestId('answer-code-lang')).toHaveValue('zig')
  await expect(codeBlocks.first().locator('.cm-content')).toHaveText('const std = @import("std"); // more room')
  await expect(dock.getByTestId('check-answer').first()).toHaveValue(long)
  // ⌘/Ctrl+Enter checks from inside the code too, and the answer is shown as it was written.
  await codeBlocks.nth(1).locator('.cm-content').click()
  await page.keyboard.press('ControlOrMeta+Enter')
  await expect(dock.getByTestId('verdict').last()).toContainText('Pass')
  const sent = dock.getByTestId('answer-shown').last()
  await expect(sent).toContainText('And in Rust:')
  await expect(sent.getByTestId('code-shown')).toHaveCount(2)
  await expect(sent.getByTestId('code-shown').first()).toHaveAttribute('data-language', 'zig')
  await expect(sent.getByTestId('code-shown').first()).toContainText('Zig')
  await expect(sent.getByTestId('code-shown').first().locator('.tok-keyword')).toHaveText('const')
  await expect(sent.getByTestId('code-shown').nth(1).locator('pre')).toHaveText('fn main() {}')
  await shot(page, 'answer-code-sent')
  await dock.getByTestId('phase-next').click()
  await expect(dock.getByTestId('phase-distinguish')).toHaveClass(/active/)

  await dock.getByTestId('check-answer').fill(long)
  await dock.getByTestId('check-submit').click()
  await expect(dock.getByTestId('verdict').last()).toContainText('Pass')
  await dock.getByTestId('phase-next').click()
  await expect(dock.getByTestId('phase-wrap')).toHaveClass(/active/)
  await dock.getByTestId('finish-session').click()
  await expect(dock).toContainText('Session complete')
  await expect(page.locator('.status-dot.mastered').first()).toBeVisible()
  await dock.getByTestId('close-finished').click()
  await expect(dock).toHaveCount(0)
  await expect(page.getByTestId('tab-lessons')).toHaveAttribute('aria-selected', 'true')
  // The plan counts what is mastered in each part.
  await expect(page.getByTestId('milestone-progress').first()).toHaveText('1/3')
  await shot(page, 'lessons')

  // --- Notes ---------------------------------------------------------------------------------
  // A plain notepad: past notes, and a rich editor for a new one. It saves as you type.
  await page.getByTestId('tab-notes').click()
  await page.getByTestId('note-new').click()
  await page.getByTestId('note-title').fill('Eigen in my words')
  await expect(page.getByTestId('note-title')).toHaveValue('Eigen in my words')
  const editor = page.getByTestId('note-editor')
  await page.getByTestId('note-title').press('Enter') // Enter moves from the title into the note
  await page.keyboard.type('Eigenvectors are the directions a matrix ')
  await page.getByTestId('fmt-bold').click()
  await page.keyboard.type('only stretches')
  await page.getByTestId('fmt-bold').click()
  await page.keyboard.type('. In symbols: $Av = \\lambda v$ and done.')
  await expect(editor.locator('strong')).toHaveText('only stretches')
  await expect(page.getByTestId('note-title')).toHaveValue('Eigen in my words')
  await expect(editor).toContainText('Eigenvectors are the directions')
  await expect(editor.getByTestId('note-math')).toHaveCount(1)
  await expect(editor.locator('.katex').first()).toBeVisible()
  await page.keyboard.press('Enter')
  await page.getByTestId('fmt-checklist').click()
  await page.keyboard.type('Review on Friday')
  await expect(editor.locator('ul[data-type=taskList] li')).toHaveCount(1)
  await expect(page.getByTestId('note-status')).toHaveText('Saved')
  await shot(page, 'note-editor')
  await page.getByTestId('note-back').click()
  await expect(page.getByTestId('note-row').first().locator('b')).toHaveText('Eigen in my words')
  await expect(page.getByTestId('note-row').first()).toContainText('only stretches')
  await expect(page.getByTestId('note-row').first()).toContainText('and done. Review on Friday')
  // Reopening keeps the formatting; search finds it.
  await page.getByTestId('notes-search').fill('no such note')
  await page.getByTestId('notes-clear-search').click()
  await expect(page.getByTestId('notes-search')).toHaveValue('')
  await expect(page.getByTestId('notes-search')).toBeFocused()
  await page.getByTestId('notes-search').fill('stretches')
  await page.getByTestId('notes-search-clear').click()
  await expect(page.getByTestId('notes-search')).toHaveValue('')
  await expect(page.getByTestId('notes-search')).toBeFocused()
  await page.getByTestId('notes-search').fill('stretches')
  await page.getByTestId('note-row').first().click()
  await expect(page.getByTestId('note-editor').locator('strong')).toHaveText('only stretches')
  await expect(page.getByTestId('note-editor').getByTestId('note-math')).toHaveCount(1)
  await page.getByTestId('note-back').click()
  await page.getByTestId('notes-search').fill('')

  // --- Split the panel: two tabs at once ---------------------------------------------------------
  const box = async (id: string) => (await page.getByTestId(id).boundingBox())!
  await expect(page.getByTestId('split-head')).toHaveCount(0)
  await page.getByTestId('split-toggle').click()
  await expect(page.getByTestId('split-head')).toBeVisible()
  await expect(page.getByTestId('page-notes')).toHaveClass(/slot-a/)
  await expect(page.getByTestId('page-browser')).toHaveClass(/slot-b/)
  expect((await box('page-browser')).x).toBeGreaterThan((await box('page-notes')).x + 100) // side by side
  // The divider between the halves moves with the arrow keys along its axis; Home evens it out.
  const splitDivider = page.getByTestId('split-divider')
  await splitDivider.focus()
  await page.keyboard.press('Home')
  await expect(splitDivider).toHaveAttribute('aria-valuenow', '50')
  await page.keyboard.press('ArrowRight')
  await expect(splitDivider).toHaveAttribute('aria-valuenow', '55')
  await page.keyboard.press('ArrowLeft')
  await page.keyboard.press('ArrowLeft')
  await expect(splitDivider).toHaveAttribute('aria-valuenow', '45')
  await page.keyboard.press('ArrowDown') // the other axis does nothing side by side
  await expect(splitDivider).toHaveAttribute('aria-valuenow', '45')
  await page.keyboard.press('Home')
  await expect(splitDivider).toHaveAttribute('aria-valuenow', '50')
  // Sources in the split, next to the notes; then stacked.
  await page.getByTestId('split-tab-sources').click()
  await expect(page.getByTestId('page-sources')).toHaveClass(/slot-b/)
  await page.getByTestId('view-text').click() // the reload during the lesson went back to page view
  await expect(page.getByTestId('page-sources').getByTestId('reader')).toBeVisible()
  await expect(page.getByTestId('page-browser')).toHaveClass(/inactive/)
  await page.getByTestId('split-dir').click()
  expect((await box('page-sources')).y).toBeGreaterThan((await box('page-notes')).y + 100) // stacked
  // Picking the split's tab in the main tab bar swaps the halves.
  await page.getByTestId('tab-sources').click()
  await expect(page.getByTestId('page-sources')).toHaveClass(/slot-a/)
  await expect(page.getByTestId('page-notes')).toHaveClass(/slot-b/)
  await shot(page, 'split')
  await page.getByTestId('split-dir').click()
  await page.getByTestId('split-close').click()
  await expect(page.getByTestId('split-head')).toHaveCount(0)
  await page.getByTestId('tab-notes').click()

  // --- Swap the chat and the panel; hide the panel --------------------------------------------
  await page.getByTestId('swap').click()
  await expect.poll(async () => (await box('panel')).x - (await box('chat-pane')).x).toBeLessThan(0)
  await page.getByTestId('toggle-panel').click()
  await expect(page.getByTestId('panel')).toHaveCount(0)
  await page.getByTestId('toggle-panel').click()
  await page.getByTestId('swap').click()
  await shot(page, 'notes')

  // --- Keyboard: the frequent moves have shortcuts -----------------------------------------------
  const chatTitleNow = await page.getByTestId('chat-title').innerText()
  await page.keyboard.press('ControlOrMeta+n')
  await expect(page.getByTestId('chat-hero')).toBeVisible()
  await page.keyboard.press('Control+Tab')
  await expect(page.getByTestId('chat-hero')).toHaveCount(0)
  await page.keyboard.press('ControlOrMeta+\\')
  await expect(page.getByTestId('panel')).toHaveCount(0)
  await page.keyboard.press('ControlOrMeta+\\')
  await expect(page.getByTestId('panel')).toBeVisible()
  await page.keyboard.press('ControlOrMeta+,')
  await expect(page.getByTestId('shortcuts')).toBeVisible()
  await page.keyboard.press('Escape')
  await expect(page.getByTestId('shortcuts')).toHaveCount(0)
  await expect(page.getByTestId('chat-title')).toHaveText(chatTitleNow)
  // "/" goes to the prompt box from anywhere and lists the tools.
  await page.getByTestId('chat-body').click({ position: { x: 4, y: 4 } })
  await page.keyboard.press('/')
  await expect(page.getByTestId('slash-menu')).toBeVisible()
  await page.keyboard.press('Escape')
  await page.getByTestId('ask-input').last().fill('')
  // A double-click on the divider puts the panel back to its default width.
  const divider = (await box('splitter'))!
  await page.mouse.move(divider.x + divider.width / 2, divider.y + 300)
  await page.mouse.down()
  await page.mouse.move(divider.x - 120, divider.y + 300, { steps: 4 })
  await page.mouse.up()
  await expect.poll(async () => (await box('panel')).width).toBeGreaterThan(640)
  await page.getByTestId('splitter').dblclick()
  await expect.poll(async () => Math.round((await box('panel')).width)).toBe(560)
  // The divider moves with the arrow keys too; Home resets it.
  const splitter = page.getByTestId('splitter')
  await splitter.focus()
  await page.keyboard.press('ArrowLeft')
  await expect(splitter).toHaveAttribute('aria-valuenow', '584')
  await expect.poll(async () => Math.round((await box('panel')).width)).toBe(584)
  await page.keyboard.press('ArrowRight')
  await page.keyboard.press('ArrowRight')
  await expect(splitter).toHaveAttribute('aria-valuenow', '536')
  await page.keyboard.press('Home')
  await expect(splitter).toHaveAttribute('aria-valuenow', '560')
  // On a small window with the sidebar open, the width it reports stays within the range it reports.
  const splitterRange = async () => {
    const [now, min, max] = await Promise.all(['aria-valuenow', 'aria-valuemin', 'aria-valuemax'].map(async (a) => Number(await splitter.getAttribute(a))))
    return { now, min, max }
  }
  await page.setViewportSize({ width: 1040, height: 680 })
  await expect(page.getByTestId('sidebar')).toBeVisible()
  await expect.poll(async () => (await splitterRange()).max).toBeLessThan(560)
  for (const key of [null, 'ArrowLeft', 'ArrowRight', 'Home']) {
    if (key) await page.keyboard.press(key)
    const { now, min, max } = await splitterRange()
    expect(min, `after ${key ?? 'resizing the window'}`).toBeLessThanOrEqual(now)
    expect(now, `after ${key ?? 'resizing the window'}`).toBeLessThanOrEqual(max)
  }
  await page.keyboard.press('ArrowRight')
  await expect
    .poll(async () => {
      const r = await splitterRange()
      return r.max - r.now
    })
    .toBeGreaterThan(0)
  await page.keyboard.press('Home')
  await page.setViewportSize({ width: 1440, height: 920 })
  await expect(splitter).toHaveAttribute('aria-valuenow', '560')

  // --- Focus timer: blocks and breaks in the learner's rhythm, kept across reloads ---------------
  const timer = page.getByTestId('focus-timer')
  await timer.click()
  const focusMenu = page.getByTestId('focus-menu')
  await expect(page.getByTestId('focus-phase')).toHaveText('Focus')
  await expect(page.getByTestId('focus-clock')).toHaveText('25:00')
  await page.getByRole('button', { name: 'Less focus' }).click()
  await expect(page.getByTestId('focus-focusMinutes').getByTestId('focus-value')).toHaveText('20 min')
  await expect(page.getByTestId('focus-clock')).toHaveText('20:00')
  expect(await page.evaluate(() => window.mint.settings.get().then((s) => s.focus.focusMinutes))).toBe(20)
  await page.getByTestId('focus-start').click()
  const pillTime = page.getByTestId('focus-pill-time')
  await expect(pillTime).toHaveText(/^19:5\d$/, { timeout: 3000 }) // counting down
  await shot(page, 'focus-timer')
  await page.getByTestId('focus-start').click() // pause
  await expect(timer).toHaveClass(/paused/)
  const pausedAt = await pillTime.textContent()
  await page.keyboard.press('Escape')
  await expect(focusMenu).toHaveCount(0)
  await page.reload()
  await expect(pillTime).toHaveText(pausedAt!)
  // A block that ends rings in, and the break is ready to start.
  await page.evaluate(() => localStorage.setItem('mint.focus.state', JSON.stringify({ phase: 'focus', endsAt: Date.now() + 1500, left: null, done: 0 })))
  await page.reload()
  await expect(page.getByText('Focus block done. Take a 5-minute break.')).toBeVisible({ timeout: 5000 })
  await expect(timer).toHaveClass(/break/)
  await expect(pillTime).toHaveText('Break')
  await timer.click()
  await expect(page.getByTestId('focus-phase')).toHaveText('Short break')
  await expect(page.getByTestId('focus-clock')).toHaveText('5:00')
  await expect(page.getByTestId('focus-today')).toHaveText('Today: 1 block · 20 min focused')
  await page.getByTestId('focus-reset').click()
  await expect(page.getByTestId('focus-phase')).toHaveText('Focus')
  await page.keyboard.press('Escape')
  await expect(timer).not.toHaveClass(/focus-pill/)

  // --- No materials: the tutor finds trusted sources in the chat --------------------------------
  await page.getByTestId('new-class').click()
  await page.getByTestId('new-course-empty').click()
  await expect(page.getByTestId('chat-hero')).toContainText('What do you want to learn?')
  await say(page, 'I want to learn linear algebra')
  await expect(page.getByTestId('sidebar-class').first()).toContainText('Linear algebra')
  await page.getByTestId('questions-skip').click()
  const proposal = page.getByTestId('proposal').first()
  await expect(proposal).toBeVisible({ timeout: 20_000 })
  await proposal.locator('input[type=checkbox]').check()
  await page.getByTestId('approve-proposals').click()
  await expect(page.getByTestId('plan-widget')).toBeVisible({ timeout: 20_000 })
  await expect(page.getByTestId('source-tab')).toHaveCount(1)
  await shot(page, 'trusted')

  // A lesson can be taken out of the plan; the others stay.
  await page.getByTestId('tab-lessons').click()
  const planned = page.getByTestId('topic-row')
  const lessonCount = await planned.count()
  expect(lessonCount).toBeGreaterThan(1)
  await planned.last().hover()
  await expect(planned.last().getByTestId('topic-remove')).toBeVisible()
  await shot(page, 'lesson-remove')
  await planned.last().getByTestId('topic-remove').click()
  await expect(planned).toHaveCount(lessonCount - 1)
  await shot(page, 'lesson-removed')

  // A chat is deleted from its row in the sidebar; the class stays, with a new chat ready.
  const chatRows = await page.getByTestId('sidebar-chat').count()
  expect(chatRows).toBeGreaterThan(0)
  await page.getByTestId('sidebar-class').first().hover()
  await expect(page.getByTestId('sidebar-delete-class').first()).toBeVisible()
  await shot(page, 'sidebar-delete')
  await page.getByTestId('sidebar-chat').first().hover()
  await page.getByTestId('sidebar-delete-chat').first().click()
  await expect(page.getByTestId('sidebar-chat')).toHaveCount(chatRows - 1)
  await expect(page.getByTestId('sidebar-class')).toHaveCount(2)

  // Delete it; the other class opens.
  await page.getByTestId('class-menu').click()
  await page.getByTestId('delete-class').click()
  await expect(page.getByTestId('sidebar-class')).toHaveCount(1)
  await expect(page.getByTestId('panel')).toBeVisible() // the remaining class has loaded
  await expectShellInPlace(page)

  // Settings can put the open lesson in a Study tab beside the chat instead, and the dock can send it there.
  await page.getByTestId('nav-settings').click()
  await expect(page.getByTestId('lessons-in-dock')).toHaveAttribute('aria-checked', 'true')
  await page.getByTestId('lessons-in-tab').click()
  await expect(page.getByTestId('lessons-in-tab')).toHaveAttribute('aria-checked', 'true')
  await page.getByTestId('sidebar-class').click()
  await page.getByTestId('tab-lessons').click()
  await page.getByTestId('start-session').click()
  await expect(page.getByTestId('tab-study')).toHaveAttribute('aria-selected', 'true')
  await expect(page.getByTestId('page-study').getByTestId('brief')).toBeVisible()
  await expect(page.getByTestId('lesson-dock')).toHaveCount(0)
  await page.getByTestId('study-to-dock').click()
  await expect(page.getByTestId('lesson-dock').getByTestId('brief')).toBeVisible()
  await expect(page.getByTestId('tab-study')).toHaveCount(0)
  await page.getByTestId('lesson-dock-to-tab').click()
  await expect(page.getByTestId('page-study').getByTestId('brief')).toBeVisible()
  await page.getByTestId('nav-settings').click()
  await page.getByTestId('lessons-in-dock').click()
  await page.getByTestId('sidebar-class').click()
  await page.getByTestId('lesson-dock-close').click()

  // The sidebar folds away and comes back (button, or ⌘B / Ctrl+B), and stays put across a reload.
  await page.getByTestId('sidebar-collapse').click()
  await expect(page.getByTestId('sidebar')).toHaveCount(0)
  await expect(page.getByTestId('sidebar-expand')).toBeVisible()
  await expectShellInPlace(page, { sidebar: false })
  // The show button floats over the header, which drags the window. Electron applies drag areas in
  // document order, so nothing draggable may follow the button, or a real click drags the window
  // instead of pressing it (the synthetic clicks here would still pass).
  const dragAreas = await page.evaluate(() => {
    const button = document.querySelector('[data-testid=sidebar-expand]')!
    const drags = Array.from(document.querySelectorAll('*')).filter((el) => getComputedStyle(el).getPropertyValue('app-region') === 'drag')
    return { total: drags.length, after: drags.filter((el) => button.compareDocumentPosition(el) & Node.DOCUMENT_POSITION_FOLLOWING).length }
  })
  expect(dragAreas.total).toBeGreaterThan(0)
  expect(dragAreas.after).toBe(0)
  await page.reload()
  await expect(page.getByTestId('sidebar-expand')).toBeVisible()
  await page.getByTestId('sidebar-expand').click()
  await expect(page.getByTestId('sidebar')).toBeVisible()
  await page.keyboard.press('ControlOrMeta+B')
  await expect(page.getByTestId('sidebar')).toHaveCount(0)
  await page.keyboard.press('ControlOrMeta+B')
  await expect(page.getByTestId('sidebar')).toBeVisible()

  // The Coach style answers on the help ladder: a pointer first, more help on request.
  await page.getByTestId('nav-settings').click()
  await page.getByTestId('tutor-coach').click()
  await expect(page.getByTestId('tutor-coach')).toHaveAttribute('aria-checked', 'true')
  await page.getByTestId('sidebar-class').click()
  await page.getByTestId('new-chat').click()
  await say(page, 'Where does the characteristic equation come from?')
  await expect(page.locator('.rung-tag').last()).not.toHaveText('Explanation')
  await page.getByTestId('more-help').click()
  await expect(page.getByTestId('tutor-message')).toHaveCount(2)
  await page.getByTestId('nav-settings').click()
  await page.getByTestId('tutor-teach').click()

  expect(m.errors.filter((e) => !/Download the React DevTools|Electron Security Warning/.test(e))).toEqual([])
})

test('a learner has their material explained in a simple class, and a quick course written on a topic', async () => {
  m = await launch({ pick: [materialsFolder()] })
  const { page } = m
  page.on('dialog', (d) => void d.accept())
  await page.getByTestId('nav-settings').click()
  await page.getByTestId('provider-demo').click()

  // --- The ways to start a class ---------------------------------------------------------------
  await page.getByTestId('new-class').click()
  const menu = page.getByTestId('new-class-menu')
  await expect(menu).toContainText('Simple class')
  await expect(menu).toContainText('Quick course')
  await shot(page, 'new-class-menu')
  await page.keyboard.press('Escape')
  await expect(menu).toHaveCount(0)

  // --- A class from links: what is on the web is material too ----------------------------------------
  await expect(page.getByTestId('welcome-links')).toBeVisible()
  await page.getByTestId('new-class').click()
  await page.getByTestId('new-links').click()
  const linksDialog = page.getByTestId('links-dialog')
  await expect(linksDialog).toBeVisible()
  await expect(page.getByTestId('links-add')).toBeDisabled()
  // Pasted in any shape: in a sentence, one per line. A file on GitHub is read as the file, not as the page around it.
  await page.getByTestId('links-input').fill('Read these: https://en.wikipedia.org/wiki/Linear_algebra,\nhttps://github.com/mint-fixture/notes/blob/main/eigen.md')
  await expect(page.getByTestId('links-add')).toContainText('Start with 2 links')
  await page.getByTestId('links-mode-simple').click()
  await expect(page.getByTestId('links-mode-simple')).toHaveClass(/on/)
  // Faded in all the way before the picture.
  await expect(page.getByTestId('links-dialog-backdrop')).toHaveCSS('opacity', '1')
  await shot(page, 'links-dialog')
  await page.getByTestId('links-add').click()
  await expect(linksDialog).toHaveCount(0)
  await expect(page.getByTestId('source-tab')).toHaveCount(2, { timeout: 20_000 })
  await expect(page.getByTestId('tab-lessons')).toContainText('Contents')
  // The class takes its name from the first link.
  await expect(page.getByTestId('sidebar-class')).not.toContainText('New class')

  // A link pasted into the chat box is offered as material, and the box is left free for the question.
  await page.getByTestId('ask-input').fill('https://www.britannica.com/search?query=Linear%20algebra')
  await expect(page.getByTestId('composer-links')).toContainText('britannica.com')
  await shot(page, 'composer-link')
  await page.getByTestId('composer-add-links').click()
  await expect(page.getByTestId('composer-links')).toHaveCount(0)
  await expect(page.getByTestId('ask-input')).toHaveValue('')
  await expect(page.getByTestId('source-tab')).toHaveCount(3, { timeout: 20_000 })

  // From the Sources tab too. A link the class already has is not added twice.
  await page.getByTestId('tab-sources').click()
  await page.getByTestId('add-link').click()
  await page.getByTestId('links-input').fill('en.wikipedia.org/wiki/Linear_algebra')
  await expect(page.getByTestId('links-add')).toContainText('Add link')
  await page.getByTestId('links-input').press('Enter')
  await expect(linksDialog).toHaveCount(0)
  await expect(page.getByTestId('toast-error')).toContainText('already in this class')
  await expect(page.getByTestId('source-tab')).toHaveCount(3)
  // And from the chat box's menu; Escape puts the dialog away.
  await page.getByTestId('composer-actions').click()
  await page.getByTestId('action-add-links').click()
  await expect(linksDialog).toBeVisible()
  await page.keyboard.press('Escape')
  await expect(linksDialog).toHaveCount(0)

  // A class is deleted from its row in the sidebar.
  await page.getByTestId('tab-lessons').click()
  await expect(page.getByTestId('contents-item').first()).toBeVisible({ timeout: 20_000 })
  await expect(page.getByTestId('contents-refresh')).toBeEnabled()
  await page.getByTestId('sidebar-class').hover()
  await page.getByTestId('sidebar-delete-class').click()
  await expect(page.getByTestId('sidebar-class')).toHaveCount(0)
  await expect(page.getByTestId('welcome-links')).toBeVisible()

  // --- Simple: no intake and no plan, a list of what the material contains ------------------------
  await page.getByTestId('new-class').click()
  await page.getByTestId('new-simple').click()
  await expect(page.getByTestId('sidebar-class')).toContainText('Linear Algebra')
  // The prompt is ready at once: nothing asks what you want to learn first.
  await expect(page.locator('.hero-title')).toHaveText('Linear Algebra')
  await expect(page.getByTestId('tab-lessons')).toContainText('Contents')
  await expect(page.getByTestId('tab-study')).toHaveCount(0)
  await page.getByTestId('tab-lessons').click()
  const items = page.getByTestId('contents-item')
  await expect(items.first()).toBeVisible({ timeout: 20_000 })
  expect(await items.count()).toBeGreaterThan(1)
  const firstTitle = await items.first().locator('.plan-topic-title').innerText()
  const secondTitle = await items.nth(1).locator('.plan-topic-title').innerText()
  // The first things in the material are one click away from the new chat, too.
  await expect(page.getByTestId('hero-chip').first()).toHaveText(firstTitle)
  await expectShellInPlace(page)
  await shot(page, 'simple-contents')

  // A simple class has no lessons to start.
  await page.getByTestId('ask-input').fill('/')
  await expect(page.getByTestId('slash-menu')).toContainText('/quiz')
  await expect(page.getByTestId('slash-menu')).not.toContainText('/lesson')
  await page.getByTestId('ask-input').fill('')
  await page.getByTestId('composer-actions').click()
  await expect(page.getByTestId('composer-actions')).toHaveAttribute('aria-haspopup', 'dialog')
  await expect(page.getByRole('dialog', { name: 'Actions' })).toBeVisible()
  await expect(page.getByTestId('action-quiz')).toBeVisible()
  await expect(page.getByTestId('action-lesson')).toHaveCount(0)
  await page.keyboard.press('Escape')

  // Pick an item: the tutor explains it in a chat of its own.
  await items.first().getByTestId('contents-explain').click()
  await expect(page.getByTestId('chat-title')).toHaveText(firstTitle)
  await expect(page.getByTestId('user-message')).toHaveText(`Explain: ${firstTitle}`)
  await expect(page.getByTestId('tutor-message')).toHaveCount(1)
  await expect(page.getByTestId('tutor-streaming')).toHaveCount(0)
  await expect(page.getByTestId('sidebar-chat')).toHaveCount(1)
  await expect(items.first().getByTestId('contents-explain')).toHaveText('Open')
  await expect(page.getByTestId('contents-explained')).toHaveText('1 explained')
  // Another item gets another chat, not a place in the middle of this one.
  await items.nth(1).getByTestId('contents-explain').click()
  await expect(page.getByTestId('chat-title')).toHaveText(secondTitle)
  await expect(page.getByTestId('tutor-message')).toHaveCount(1)
  await expect(page.getByTestId('sidebar-chat')).toHaveCount(2)
  // An item that was explained opens its chat again: nothing is explained twice.
  await items.first().getByTestId('contents-explain').click()
  await expect(page.getByTestId('chat-title')).toHaveText(firstTitle)
  await expect(page.getByTestId('sidebar-chat')).toHaveCount(2)
  await expect(page.getByTestId('tutor-message')).toHaveCount(1)
  await shot(page, 'simple-explained')
  // The chip on an item opens the passage it comes from.
  await items.first().getByTestId('contents-source').first().click()
  await expect(page.getByTestId('page-sources')).toHaveClass(/active/)
  await expect(page.getByTestId('reader').or(page.getByTestId('pdf-view')).first()).toBeVisible()

  // The mode belongs to the class: it can become a course, and go back.
  await page.getByTestId('class-menu').click()
  await expect(page.getByTestId('mode-simple')).toHaveClass(/on/)
  await page.getByTestId('mode-course').click()
  await expect(page.getByTestId('tab-lessons')).toContainText('Lessons')
  await page.getByTestId('class-menu').click()
  await expect(page.getByTestId('mode-course')).toHaveClass(/on/)
  await page.getByTestId('mode-simple').click()
  await expect(page.getByTestId('tab-lessons')).toContainText('Contents')
  await page.getByTestId('tab-lessons').click()
  await expect(page.getByTestId('contents-explained')).toHaveText('2 explained')

  // --- Quick: describe what you want, read the course mint writes ---------------------------------
  await page.getByTestId('new-class').click()
  await page.getByTestId('new-quick').click()
  await expect(page.getByTestId('chat-hero')).toContainText('What do you want to learn?')
  await expect(page.getByTestId('tab-lessons')).toContainText('Course')
  await expect(page.getByTestId('course-empty')).toBeVisible()
  await page.getByTestId('quick-length-20').click()
  await expect(page.getByTestId('quick-length-20')).toHaveClass(/on/)
  await shot(page, 'quick-new')
  await say(page, 'Teach me binary search')
  // The chat keeps a pointer to the course; the course itself is read beside it.
  await expect(page.getByTestId('course-widget')).toBeVisible()
  await expect(page.getByTestId('course-title')).toHaveText('Binary search')
  await expect(page.getByTestId('sidebar-class').first()).toContainText('Binary search')
  await expect(page.getByTestId('course-part')).toHaveCount(3)
  await expect(page.getByTestId('course-toc-item')).toHaveCount(3)
  // Written part by part, then done: nothing is left to stop or to continue.
  await expect(page.getByTestId('course-status')).toHaveCount(0, { timeout: 20_000 })
  await expect(page.getByTestId('course-pending')).toHaveCount(0)
  await expect(page.getByTestId('course-widget-status')).toHaveText('20 min to read · 3 parts')
  // It is the tutor's text like any other: code is coloured and formulas are set.
  await expect(page.locator('.course-part .tok-keyword').first()).toBeVisible()
  await expect(page.locator('.course-part .katex').first()).toBeVisible()
  await expectShellInPlace(page)
  await shot(page, 'quick-course')
  // The list of parts jumps down the page.
  await page.getByTestId('course-toc-item').nth(2).click()
  await expect.poll(() => page.getByTestId('course').evaluate((el) => el.scrollTop)).toBeGreaterThan(100)
  // A passage of the course goes to the chat with the question about it.
  await selectText(page, '.course-part', 'The plain way works')
  await page.getByTestId('course-quote').click()
  await expect(page.getByTestId('composer-quote')).toContainText('The plain way works')
  await say(page, 'Why does it break?')
  await expect(page.getByTestId('tutor-message')).toHaveCount(2)
  await expect(page.getByTestId('tutor-streaming')).toHaveCount(0)
  // The card in the chat brings the course back when another tab is showing.
  await page.getByTestId('tab-notes').click()
  await page.getByTestId('open-course').click()
  await expect(page.getByTestId('page-lessons')).toHaveClass(/active/)
  // A quick course stays one: its menu offers no other mode.
  await page.getByTestId('class-menu').click()
  await expect(page.getByTestId('delete-class')).toBeVisible()
  await expect(page.getByTestId('class-mode')).toHaveCount(0)
  await page.keyboard.press('Escape')

  expect(m.errors.filter((e) => !/Download the React DevTools|Electron Security Warning/.test(e))).toEqual([])
})
