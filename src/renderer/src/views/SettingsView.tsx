import { useEffect, useRef, useState, type JSX, type KeyboardEvent, type ReactNode } from 'react'
import type { ProviderId, SecretName, Settings, TutorStyle } from '@shared/types'
import { DARK_PALETTES, DEFAULT_FONT, DEFAULT_FONT_SIZE, DEFAULT_MONO_FONT, DEFAULT_THEME, FONT_SIZES, FONTS, getPalette, LIGHT_PALETTES, MONO_FONTS, type PaletteOption } from '@shared/appearance'
import { PHASE_LABEL, STUDY_DEPTHS } from '@shared/depth'
import { normalizeDomain } from '@shared/links'
import { useApp } from '../state/app'
import { api, timeAgo } from '../lib/api'
import { useUpdates } from '../lib/useUpdates'
import { Icon } from '../components/Icon'
import { ModelSelect } from '../components/ModelPicker'
import { SHORTCUT_GROUPS, shortcutLabel } from '../lib/shortcuts'

const DARK_QUERY = '(prefers-color-scheme: dark)'

/**
 * Roving focus for a radio group (WAI-ARIA radio pattern): arrows move and select,
 * Home and End jump to the ends. Only the checked radio sits in the tab order.
 */
function onRadioGroupKeyDown(e: KeyboardEvent<HTMLElement>): void {
  if (e.altKey || e.ctrlKey || e.metaKey) return
  const radios = Array.from(e.currentTarget.querySelectorAll<HTMLButtonElement>('[role="radio"]:not(:disabled)'))
  if (!radios.length) return
  const focused = radios.findIndex((r) => r === document.activeElement)
  const current = focused >= 0 ? focused : radios.findIndex((r) => r.getAttribute('aria-checked') === 'true')
  let next: number
  switch (e.key) {
    case 'ArrowRight':
    case 'ArrowDown':
      next = (current + 1) % radios.length
      break
    case 'ArrowLeft':
    case 'ArrowUp':
      next = (current - 1 + radios.length) % radios.length
      break
    case 'Home':
      next = 0
      break
    case 'End':
      next = radios.length - 1
      break
    default:
      return
  }
  e.preventDefault()
  const target = radios[next]
  if (!target) return
  target.focus()
  target.click()
}

/** Props every option in a radio group shares: checked state and roving tab stop. */
function radioProps(selected: boolean) {
  return { type: 'button', role: 'radio', 'aria-checked': selected, tabIndex: selected ? 0 : -1 } as const
}

export function SettingsView({ onBack }: { onBack?: () => void } = {}): JSX.Element {
  const { settings, setSettings, run, route } = useApp()
  const [testing, setTesting] = useState<ProviderId | null>(null)
  const [test, setTest] = useState<{ provider: ProviderId; ok: boolean; message: string } | null>(null)
  const [anthropicKey, setAnthropicKey] = useState('')
  const [domain, setDomain] = useState('')
  const [domainError, setDomainError] = useState<string | null>(null)
  const [domainsOpen, setDomainsOpen] = useState(false)
  const [systemDark, setSystemDark] = useState(() => window.matchMedia(DARK_QUERY).matches)

  useEffect(() => {
    const media = window.matchMedia(DARK_QUERY)
    const onChange = (e: MediaQueryListEvent) => setSystemDark(e.matches)
    media.addEventListener('change', onChange)
    return () => media.removeEventListener('change', onChange)
  }, [])

  // Opened on a section: bring it to the top. Scrolls the page itself (scrollIntoView would move the app shell too).
  const pageRef = useRef<HTMLDivElement>(null)
  const shortcutsRef = useRef<HTMLHeadingElement>(null)
  const appearanceRef = useRef<HTMLHeadingElement>(null)
  const loaded = Boolean(settings)
  useEffect(() => {
    if (!loaded || route.name !== 'settings' || !route.section) return
    const page = pageRef.current
    const heading = route.section === 'appearance' ? appearanceRef.current : shortcutsRef.current
    if (!page || !heading) return
    page.scrollTo({ top: heading.getBoundingClientRect().top - page.getBoundingClientRect().top + page.scrollTop - 16, behavior: 'smooth' })
  }, [route, loaded])

  if (!settings) return <div className="page-inner empty">Loading…</div>
  const depth = STUDY_DEPTHS.find((d) => d.id === settings.studyDepth) ?? STUDY_DEPTHS[STUDY_DEPTHS.length - 1]
  const isDefaultAppearance = settings.theme === DEFAULT_THEME && settings.font === DEFAULT_FONT && settings.monoFont === DEFAULT_MONO_FONT && settings.fontSize === DEFAULT_FONT_SIZE
  const light = getPalette('light').tokens
  const dark = getPalette('dark').tokens

  const update = async (patch: Partial<Settings>) => {
    const s = await run(() => api.settings.update(patch))
    if (s) setSettings(s)
  }

  async function testProvider(p: ProviderId) {
    setTesting(p)
    const res = await run(() => api.settings.testProvider(p))
    setTesting(null)
    if (res) setTest({ provider: p, ...res })
  }

  async function saveKey(name: SecretName, value: string | null) {
    const s = await run(() => api.settings.setSecret(name, value), value ? 'Key saved securely.' : 'Key removed.')
    if (s) {
      setSettings(s)
      setAnthropicKey('')
    }
  }

  function addDomain() {
    if (!settings) return
    const clean = normalizeDomain(domain)
    if (!clean) {
      setDomainError('Enter a domain like ocw.mit.edu.')
      return
    }
    if (settings.trustedDomains.includes(clean)) {
      setDomainError(`${clean} is already in the list.`)
      return
    }
    void update({ trustedDomains: [...settings.trustedDomains, clean] }).then(() => {
      setDomain('')
      setDomainError(null)
      // Show the list so the learner sees the new domain land.
      setDomainsOpen(true)
    })
  }

  const providers: { id: ProviderId; title: string; desc: ReactNode }[] = [
    { id: 'claude', title: 'Claude Agent SDK', desc: 'Uses your Claude login or an Anthropic API key.' },
    {
      id: 'codex',
      title: 'Codex app-server',
      desc: (
        <>
          Uses your local <code>codex</code> CLI and its login.
        </>
      )
    },
    { id: 'demo', title: 'Demo (offline)', desc: 'Scripted answers to explore the app. Not a model.' }
  ]
  const tutorStyles: { id: TutorStyle; title: string; desc: string }[] = [
    { id: 'teach', title: 'Teach', desc: 'Explains every question in depth, in its own words, with your materials as the reference.' },
    { id: 'coach', title: 'Coach', desc: 'Least help first: a pointer, then a guiding question, a hint, and the full explanation when you ask.' }
  ]

  const paletteSwatch = (p: PaletteOption) => {
    const active = settings.theme === p.id
    return (
      <button key={p.id} {...radioProps(active)} className={`theme-swatch ${active ? 'on' : ''}`} onClick={() => void update({ theme: p.id })} data-testid={`theme-${p.id}`}>
        <span className="theme-preview" aria-hidden="true">
          <span className="theme-preview-side" style={{ background: p.tokens['--bg-sidebar'] }} />
          <span className="theme-preview-main" style={{ background: p.tokens['--bg'] }}>
            <span className="theme-preview-card" style={{ background: p.tokens['--surface'] }}>
              <span className="theme-preview-line" style={{ background: p.tokens['--fg'] }} />
              <span className="theme-preview-dot" style={{ background: p.tokens['--accent'] }} />
            </span>
          </span>
        </span>
        <span className="theme-swatch-foot">
          <span className="theme-swatch-name">{p.label}</span>
          {active && <Icon name="check" size={11} className="theme-swatch-check" />}
        </span>
      </button>
    )
  }
  const systemActive = settings.theme === 'system'

  return (
    <>
      <div className="topbar">
        {onBack && (
          <button className="icon-btn" onClick={onBack} title="Back (Esc)" aria-label="Back" data-testid="settings-back">
            <Icon name="back" size={15} />
          </button>
        )}
        <div className="crumbs">
          <b>Settings</b>
        </div>
      </div>
      <div className="page" ref={pageRef}>
        <div className="page-inner page-narrow">
          <h1 className="page-title">Settings</h1>

          <h2 className="section-title">Agent harness</h2>
          <div className="radio-cards" role="radiogroup" aria-label="Agent harness" onKeyDown={onRadioGroupKeyDown}>
            {providers.map((p) => (
              <button
                key={p.id}
                {...radioProps(settings.provider === p.id)}
                className={`radio-card ${settings.provider === p.id ? 'on' : ''}`}
                onClick={() => void update({ provider: p.id })}
                data-testid={`provider-${p.id}`}
              >
                <b>{p.title}</b>
                <span className="small muted">{p.desc}</span>
              </button>
            ))}
          </div>
          <div className="row" style={{ marginTop: 12 }}>
            <button className="btn" disabled={testing !== null} onClick={() => testProvider(settings.provider)} data-testid="test-provider">
              {testing ? <span className="spinner" /> : <Icon name="shield" size={14} />} Test connection
            </button>
            {test && test.provider === settings.provider && (
              <span className="small" style={{ color: test.ok ? 'var(--ok)' : 'var(--danger)' }} data-testid="test-result">
                {test.ok ? '✓' : '✕'} {test.message}
              </span>
            )}
          </div>

          {settings.provider === 'claude' && (
            <div className="card" style={{ marginTop: 14 }}>
              <ModelSelect provider="claude" />
              <div className="field" style={{ marginBottom: 0 }}>
                <label htmlFor="ak">Anthropic API key (optional)</label>
                <form
                  className="row"
                  onSubmit={(e) => {
                    e.preventDefault()
                    if (anthropicKey.trim()) void saveKey('anthropic', anthropicKey)
                  }}
                >
                  <input
                    id="ak"
                    className="input"
                    type="password"
                    autoComplete="off"
                    placeholder={settings.hasAnthropicKey ? '•••••••• saved' : 'sk-ant-…'}
                    value={anthropicKey}
                    onChange={(e) => setAnthropicKey(e.target.value)}
                  />
                  <button type="submit" className="btn" disabled={!anthropicKey.trim()}>
                    Save
                  </button>
                  {settings.hasAnthropicKey && (
                    <button type="button" className="btn ghost" onClick={() => void saveKey('anthropic', null)}>
                      Remove
                    </button>
                  )}
                </form>
                <span className="hint">Without a key, mint uses the Claude login on this machine. Keys are encrypted with your system keychain.</span>
              </div>
            </div>
          )}
          {settings.provider === 'codex' && (
            <div className="card" style={{ marginTop: 14 }}>
              <ModelSelect provider="codex" />
              <span className="hint">
                Requires the <code>codex</code> CLI to be installed and logged in (<code>codex login</code>).
              </span>
            </div>
          )}

          <h2 className="section-title">How the tutor answers</h2>
          <div className="radio-cards" role="radiogroup" aria-label="How the tutor answers" onKeyDown={onRadioGroupKeyDown}>
            {tutorStyles.map((t) => (
              <button
                key={t.id}
                {...radioProps(settings.tutorStyle === t.id)}
                className={`radio-card ${settings.tutorStyle === t.id ? 'on' : ''}`}
                onClick={() => void update({ tutorStyle: t.id })}
                data-testid={`tutor-${t.id}`}
              >
                <b>{t.title}</b>
                <span className="small muted">{t.desc}</span>
              </button>
            ))}
          </div>

          <div className="section-head">
            <h2 className="section-title" ref={appearanceRef}>
              Appearance
            </h2>
            <button
              type="button"
              className="btn ghost sm"
              disabled={isDefaultAppearance}
              onClick={() => void update({ theme: DEFAULT_THEME, font: DEFAULT_FONT, monoFont: DEFAULT_MONO_FONT, fontSize: DEFAULT_FONT_SIZE })}
              data-testid="reset-appearance"
            >
              <Icon name="rotate" size={13} /> Reset to defaults
            </button>
          </div>
          <div className="card stack">
            <div className="appearance-group">
              <span className="appearance-label">Theme</span>
              <div className="theme-groups" role="radiogroup" aria-label="Theme" onKeyDown={onRadioGroupKeyDown}>
                <div className="theme-system-row">
                  <button {...radioProps(systemActive)} className={`theme-swatch ${systemActive ? 'on' : ''}`} onClick={() => void update({ theme: 'system' })} data-testid="theme-system">
                    <span className="theme-preview" aria-hidden="true">
                      <span className="theme-preview-split">
                        <span style={{ background: light['--bg'] }}>
                          <span className="theme-preview-dot" style={{ background: light['--fg'] }} />
                        </span>
                        <span style={{ background: dark['--bg'] }}>
                          <span className="theme-preview-dot" style={{ background: dark['--fg'] }} />
                        </span>
                      </span>
                    </span>
                    <span className="theme-swatch-foot">
                      <span className="theme-swatch-name">System</span>
                      {systemActive && <Icon name="check" size={11} className="theme-swatch-check" />}
                    </span>
                  </button>
                  <span className="hint theme-system-note" data-testid="theme-system-status">
                    {/* Any other theme pins the native theme, so the media query no longer reports the OS. */}
                    {systemActive ? `Follows your system (currently ${systemDark ? 'Dark' : 'Light'}).` : 'Follows your system.'}
                  </span>
                </div>
                <span className="theme-sublabel">Light</span>
                <div className="theme-grid">{LIGHT_PALETTES.map(paletteSwatch)}</div>
                <span className="theme-sublabel">Dark</span>
                <div className="theme-grid">{DARK_PALETTES.map(paletteSwatch)}</div>
              </div>
            </div>

            <div className="appearance-group">
              <span className="appearance-label">Font</span>
              <div className="font-grid" role="radiogroup" aria-label="Font" onKeyDown={onRadioGroupKeyDown}>
                {FONTS.map((f) => (
                  <button
                    key={f.id}
                    {...radioProps(settings.font === f.id)}
                    className={`font-card ${settings.font === f.id ? 'on' : ''}`}
                    style={{ fontFamily: f.stack }}
                    onClick={() => void update({ font: f.id })}
                    data-testid={`font-${f.id}`}
                  >
                    <span className="font-card-sample" aria-hidden="true">
                      Aa
                    </span>
                    <span className="font-card-name">{f.label}</span>
                    <span className="font-card-note">{f.note}</span>
                  </button>
                ))}
              </div>
            </div>

            <div className="appearance-group">
              <span className="appearance-label">Code font</span>
              <div className="mono-grid" role="radiogroup" aria-label="Code font" onKeyDown={onRadioGroupKeyDown}>
                {MONO_FONTS.map((m) => (
                  <button
                    key={m.id}
                    {...radioProps(settings.monoFont === m.id)}
                    className={`font-card ${settings.monoFont === m.id ? 'on' : ''}`}
                    style={{ fontFamily: m.stack }}
                    onClick={() => void update({ monoFont: m.id })}
                    data-testid={`mono-font-${m.id}`}
                  >
                    <span className="font-card-sample" aria-hidden="true">
                      {'fn(x)'}
                    </span>
                    <span className="font-card-name">{m.label}</span>
                    <span className="font-card-note">{m.note}</span>
                  </button>
                ))}
              </div>
            </div>

            <div className="row wrap">
              <span className="settings-row-label">Text size</span>
              <div className="tabs" role="radiogroup" aria-label="Text size" onKeyDown={onRadioGroupKeyDown}>
                {FONT_SIZES.map((s) => (
                  <button
                    key={s.id}
                    {...radioProps(settings.fontSize === s.id)}
                    className={`tab ${settings.fontSize === s.id ? 'active' : ''}`}
                    onClick={() => void update({ fontSize: s.id })}
                    data-testid={`font-size-${s.id}`}
                  >
                    {s.label}
                  </button>
                ))}
              </div>
            </div>
            <span className="hint">Scales reading, chat, and notes prose.</span>

            <div className="appearance-sample" data-testid="appearance-sample">
              <p className="appearance-sample-prose">Every idea is easier to hold once you see the problem it answered. Read a short passage, test your intuition, and keep what clicks.</p>
              <div className="appearance-sample-code">
                <span className="tok-keyword">function</span> <span className="tok-variableName tok-definition">halve</span>(n) {'{ '}
                <span className="tok-keyword">return</span> n * <span className="tok-number">0.5</span> {'} '}
                <span className="tok-comment">{'// keeps code crisp'}</span>
              </div>
            </div>
          </div>

          <h2 className="section-title">Default trusted domains</h2>
          <div className="card stack">
            <div className="domains-head">
              <span className="hint">New classes start with this list when building a curriculum from public sources. Each class keeps its own copy.</span>
              <button type="button" className="btn ghost sm" aria-expanded={domainsOpen} onClick={() => setDomainsOpen((o) => !o)} data-testid="trusted-domains-toggle">
                {domainsOpen ? 'Hide' : 'Show'} {settings.trustedDomains.length} domains
              </button>
            </div>
            {domainsOpen && (
              <div className="chips" data-testid="trusted-domains-list">
                {settings.trustedDomains.map((d) => (
                  <span key={d} className="chip">
                    {d}
                    <button type="button" aria-label={`Remove ${d}`} onClick={() => void update({ trustedDomains: settings.trustedDomains.filter((x) => x !== d) })}>
                      <Icon name="x" size={12} />
                    </button>
                  </span>
                ))}
              </div>
            )}
            <form
              className="row"
              onSubmit={(e) => {
                e.preventDefault()
                addDomain()
              }}
            >
              <input
                className="input"
                aria-label="Add trusted domain"
                placeholder="Add a domain, e.g. ocw.mit.edu"
                value={domain}
                onChange={(e) => {
                  setDomain(e.target.value)
                  setDomainError(null)
                }}
                data-testid="trusted-domain-input"
              />
              <button type="submit" className="btn" disabled={!domain.trim()}>
                Add
              </button>
            </form>
            {domainError && (
              <span className="hint warn" role="alert" data-testid="domain-error">
                {domainError}
              </span>
            )}
          </div>

          <h2 className="section-title">Study and data</h2>
          <div className="card stack">
            <div className="row wrap">
              <span className="settings-row-label">Lessons</span>
              <div className="tabs" role="radiogroup" aria-label="Where lessons show" onKeyDown={onRadioGroupKeyDown}>
                {(
                  [
                    ['dock', 'Over the chat'],
                    ['tab', 'Study tab']
                  ] as const
                ).map(([view, label]) => (
                  <button
                    key={view}
                    {...radioProps(settings.lessonView === view)}
                    className={`tab ${settings.lessonView === view ? 'active' : ''}`}
                    onClick={() => void update({ lessonView: view })}
                    data-testid={`lessons-in-${view}`}
                  >
                    {label}
                  </button>
                ))}
              </div>
            </div>
            <span className="hint">
              {settings.lessonView === 'dock'
                ? `The open lesson’s brief, reading and checks float at the top of whichever chat you’re in. Drag its bar to move it anywhere over the chat, and fold it to one line with ${shortcutLabel('foldLesson')}.`
                : 'The open lesson’s brief, reading and checks show in the Study tab beside whichever chat you’re in.'}
            </span>
            <div className="row wrap">
              <span className="settings-row-label">Study depth</span>
              <div className="tabs" role="radiogroup" aria-label="Study depth" onKeyDown={onRadioGroupKeyDown}>
                {STUDY_DEPTHS.map((d) => (
                  <button
                    key={d.id}
                    {...radioProps(settings.studyDepth === d.id)}
                    className={`tab ${settings.studyDepth === d.id ? 'active' : ''}`}
                    onClick={() => void update({ studyDepth: d.id })}
                    data-testid={`depth-${d.id}`}
                  >
                    {d.label}
                  </button>
                ))}
              </div>
            </div>
            <span className="hint" data-testid="depth-hint">
              {depth.hint} A lesson is: {['Brief', 'Read', ...depth.checks.map((k) => PHASE_LABEL[k]), 'Wrap up'].join(' → ')}. A topic is mastered once it passes{' '}
              {depth.checks.length === 1 ? 'that check' : `those ${depth.checks.length} checks`}. An open lesson changes at once, keeping any step you have already opened.
            </span>
            <div className="row">
              <span className="settings-row-label">Data folder</span>
              <code className="small" title={settings.dataDir} style={{ flex: 1, minWidth: 0, overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
                {settings.dataDir}
              </code>
              <button className="btn sm" onClick={() => void api.settings.openDataDir()}>
                <Icon name="folder" size={14} /> Open
              </button>
            </div>
            <span className="hint">Every class is a plain folder: MISSION.md, CURRICULUM.md, GLOSSARY.md, learning-records/, notes/ and your sources. It is yours.</span>
          </div>

          <h2 className="section-title" ref={shortcutsRef}>
            Keyboard shortcuts
          </h2>
          <div className="card shortcuts" data-testid="shortcuts">
            {SHORTCUT_GROUPS.map((group) => (
              <div key={group.title} className="shortcut-group">
                <div className="dlabel">{group.title}</div>
                {group.rows.map((row) => (
                  <div key={row.label} className="shortcut-row">
                    <span>{row.label}</span>
                    <span className="kbd">{row.keys}</span>
                  </div>
                ))}
              </div>
            ))}
          </div>

          <UpdatesCard />
        </div>
      </div>
    </>
  )
}

function UpdatesCard(): JSX.Element | null {
  const { status, check, download, install } = useUpdates()
  const [showNotes, setShowNotes] = useState(false)
  if (!status) return null
  const { state } = status

  let text: string
  switch (state.status) {
    case 'disabled':
      text = state.reason
      break
    case 'idle':
      text = 'mint checks for new versions in the background.'
      break
    case 'checking':
      text = 'Checking for updates…'
      break
    case 'current':
      text = `You have the latest version. Checked ${timeAgo(state.checkedAt)}.`
      break
    case 'available':
      text = `mint ${state.version} is available.`
      break
    case 'downloading':
      text = `Downloading mint ${state.version}… ${state.percent}%`
      break
    case 'ready':
      text = `mint ${state.version} is ready. It installs when you restart, or the next time mint quits.`
      break
    case 'error':
      text = state.message
      break
  }

  return (
    <>
      <h2 className="section-title">Updates</h2>
      <div className="card stack" data-testid="updates">
        <div className="row">
          <span className="settings-row-label">Version</span>
          <code className="small" data-testid="app-version">
            {status.currentVersion}
          </code>
        </div>
        <div className="row">
          <span className="small muted" style={{ flex: 1 }} data-testid="update-status">
            {text}
          </span>
          {(state.status === 'available' || state.status === 'ready') && state.notes && (
            <button className="btn sm ghost" onClick={() => setShowNotes((s) => !s)} aria-expanded={showNotes} data-testid="update-notes-toggle">
              What's new
            </button>
          )}
          {(state.status === 'idle' || state.status === 'current' || state.status === 'error') && (
            <button className="btn sm" onClick={check} data-testid="update-check">
              <Icon name="refresh" size={14} /> Check for updates
            </button>
          )}
          {state.status === 'checking' && (
            <button className="btn sm" disabled>
              <span className="spinner" /> Checking
            </button>
          )}
          {state.status === 'available' && (
            <button className="btn sm primary" onClick={download} data-testid="update-download">
              <Icon name="update" size={14} /> Download and install
            </button>
          )}
          {state.status === 'ready' && (
            <button className="btn sm primary" onClick={install} data-testid="update-install">
              <Icon name="update" size={14} /> Restart to update
            </button>
          )}
        </div>
        {showNotes && (state.status === 'available' || state.status === 'ready') && state.notes && (
          <div className="update-notes small" data-testid="update-notes">
            {state.notes}
          </div>
        )}
        {state.status === 'downloading' && (
          <div className="progress-bar">
            <div style={{ width: `${state.percent}%` }} />
          </div>
        )}
      </div>
    </>
  )
}
