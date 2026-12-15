import { useEffect, useRef, useState, type JSX } from 'react'
import { DARK_PALETTES, getPalette, LIGHT_PALETTES, type PaletteOption, type ThemePref } from '@shared/appearance'
import { useApp } from '../state/app'
import { api } from '../lib/api'
import { Icon } from './Icon'

const LIGHT_BG = getPalette('light').tokens['--bg']
const DARK_BG = getPalette('dark').tokens['--bg']

/** A quick theme switcher in the sidebar foot. Picking a theme keeps it open so learners can compare several. */
export function ThemePopover(): JSX.Element | null {
  const { settings, setSettings, run, go } = useApp()
  const [open, setOpen] = useState(false)
  const ref = useRef<HTMLDivElement>(null)
  const triggerRef = useRef<HTMLButtonElement>(null)

  useEffect(() => {
    if (!open) return
    const onDown = (e: MouseEvent) => {
      if (e.target instanceof Node && !ref.current?.contains(e.target)) setOpen(false)
    }
    const onKey = (e: KeyboardEvent) => {
      if (e.key !== 'Escape' || e.isComposing) return
      setOpen(false)
      // Only an Escape meant for the popover is consumed (in capture phase, so Settings stays open); one
      // pressed in a control the focus moved to by script still reaches that control.
      const active = document.activeElement
      if (active && active !== document.body && !ref.current?.contains(active)) return
      e.preventDefault()
      e.stopPropagation()
      triggerRef.current?.focus()
    }
    window.addEventListener('mousedown', onDown)
    window.addEventListener('keydown', onKey, true)
    return () => {
      window.removeEventListener('mousedown', onDown)
      window.removeEventListener('keydown', onKey, true)
    }
  }, [open])

  if (!settings) return null
  const theme = settings.theme
  const activeLabel = theme === 'system' ? 'System' : getPalette(theme).label

  const pick = async (next: ThemePref) => {
    if (next === theme) return
    const s = await run(() => api.settings.update({ theme: next }))
    if (s) setSettings(s)
  }

  const item = (p: PaletteOption) => {
    const on = theme === p.id
    return (
      <button key={p.id} type="button" className={`theme-popover-item ${on ? 'on' : ''}`} aria-pressed={on} onClick={() => void pick(p.id)} data-testid={`quick-theme-${p.id}`}>
        <span
          className="theme-popover-dot"
          style={{ background: `radial-gradient(circle, ${p.tokens['--accent']} 0 34%, ${p.tokens['--bg']} 36%)`, borderColor: p.tokens['--border-strong'] }}
          aria-hidden="true"
        />
        <span>{p.label}</span>
        {on && <Icon name="check" size={11} />}
      </button>
    )
  }

  return (
    <div
      ref={ref}
      onBlur={(e) => {
        // Focus moving elsewhere (e.g. `/` to the composer) closes it. A null target is a click on a
        // non-focusable spot or the window losing focus, which the outside-click handler covers.
        if (open && e.relatedTarget instanceof Node && !ref.current?.contains(e.relatedTarget)) setOpen(false)
      }}
    >
      <button
        ref={triggerRef}
        type="button"
        className={`icon-btn ${open ? 'on' : ''}`}
        onClick={() => setOpen((o) => !o)}
        title={`Theme: ${activeLabel}`}
        aria-label="Change theme"
        aria-haspopup="dialog"
        aria-expanded={open}
        data-testid="quick-theme-trigger"
      >
        <Icon name="palette" size={15} />
      </button>
      {open && (
        <div className="menu theme-popover" role="dialog" aria-label="Theme" data-testid="quick-theme-popover">
          <button
            type="button"
            className={`theme-popover-item ${theme === 'system' ? 'on' : ''}`}
            aria-pressed={theme === 'system'}
            onClick={() => void pick('system')}
            data-testid="quick-theme-system"
          >
            <span className="theme-popover-split-dot" style={{ background: `linear-gradient(135deg, ${LIGHT_BG} 50%, ${DARK_BG} 50%)` }} aria-hidden="true" />
            <span>System</span>
            {theme === 'system' && <Icon name="check" size={11} />}
          </button>
          <div className="theme-popover-group">
            <span className="theme-popover-label">Light</span>
            <div className="theme-popover-grid">{LIGHT_PALETTES.map(item)}</div>
          </div>
          <div className="theme-popover-group">
            <span className="theme-popover-label">Dark</span>
            <div className="theme-popover-grid">{DARK_PALETTES.map(item)}</div>
          </div>
          <div className="theme-popover-foot">
            <button
              type="button"
              className="menu-item"
              onClick={() => {
                setOpen(false)
                go({ name: 'settings', section: 'appearance' })
              }}
              data-testid="quick-theme-settings"
            >
              <Icon name="settings" size={13} /> All appearance settings…
            </button>
          </div>
        </div>
      )}
    </div>
  )
}
