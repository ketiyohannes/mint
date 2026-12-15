import {
  DEFAULT_FONT,
  DEFAULT_FONT_SIZE,
  DEFAULT_MONO_FONT,
  DEFAULT_THEME,
  PALETTE_TOKEN_NAMES,
  getFont,
  getFontSize,
  getMonoFont,
  isFontId,
  isFontSize,
  isMonoFontId,
  isPaletteId,
  isThemePref,
  resolvePalette,
  type FontId,
  type FontSize,
  type MonoFontId,
  type ThemePref
} from '@shared/appearance'

/** The last appearance shown, so a reload or a new window paints it before Settings arrive. */
export const THEME_PREF_KEY = 'mint.themePref'
export const FONT_KEY = 'mint.font'
export const MONO_FONT_KEY = 'mint.monoFont'
export const FONT_SIZE_KEY = 'mint.fontSize'
/** Keys earlier versions wrote: read once to carry a user's choice over, never written. */
const LEGACY_PALETTE_KEY = 'mint.palette'
const LEGACY_THEME_KEY = 'mint.theme'

export interface AppearanceSettings {
  theme: ThemePref
  font: FontId
  monoFont: MonoFontId
  fontSize: FontSize
}

export function systemPrefersDark(): boolean {
  return typeof window !== 'undefined' && Boolean(window.matchMedia?.('(prefers-color-scheme: dark)').matches)
}

/**
 * Write the resolved palette and typography onto `:root`. Every palette token
 * is set inline, so the registry in shared/appearance.ts is the only source of
 * colour and a switch never leaves a stale value behind.
 */
export function applyAppearance(next: AppearanceSettings, systemDark = systemPrefersDark(), persist = true): void {
  const palette = resolvePalette(next.theme, systemDark)
  const font = getFont(next.font)
  const mono = getMonoFont(next.monoFont)
  const size = getFontSize(next.fontSize)
  const root = document.documentElement
  root.dataset.theme = palette.appearance
  root.dataset.palette = palette.id
  root.dataset.font = font.id
  root.dataset.monoFont = mono.id
  root.dataset.fontSize = size.id
  root.style.setProperty('--font-sans', font.stack)
  root.style.setProperty('--font-mono', mono.stack)
  root.style.setProperty('--text-scale', String(size.scale))
  for (const name of PALETTE_TOKEN_NAMES) root.style.setProperty(name, palette.tokens[name])
  if (!persist) return
  try {
    localStorage.setItem(THEME_PREF_KEY, next.theme)
    localStorage.setItem(FONT_KEY, font.id)
    localStorage.setItem(MONO_FONT_KEY, mono.id)
    localStorage.setItem(FONT_SIZE_KEY, size.id)
  } catch {
    // The next start paints the defaults until Settings load.
  }
}

/**
 * The preference to paint before Settings arrive. Earlier versions stored the
 * resolved polarity ('light' or 'dark') rather than the choice, so a bare
 * polarity cannot tell explicit Light from System. Main has already set the
 * native theme source from the saved setting before the window opens, so
 * following the system here matches what main resolved in every case.
 */
export function resolveStoredTheme(storage: Pick<Storage, 'getItem'>): ThemePref {
  const pref = storage.getItem(THEME_PREF_KEY)
  if (isThemePref(pref)) return pref
  const legacyPalette = storage.getItem(LEGACY_PALETTE_KEY)
  if (isPaletteId(legacyPalette) && legacyPalette !== 'light' && legacyPalette !== 'dark') return legacyPalette
  const legacyTheme = storage.getItem(LEGACY_THEME_KEY)
  const isPolarity = (value: string | null) => value === 'light' || value === 'dark'
  if (isPolarity(legacyPalette) || isPolarity(legacyTheme)) return 'system'
  return DEFAULT_THEME
}

/** Paint the last shown theme and fonts synchronously, before React mounts. */
export function paintStoredAppearance(): void {
  const defaults: AppearanceSettings = { theme: DEFAULT_THEME, font: DEFAULT_FONT, monoFont: DEFAULT_MONO_FONT, fontSize: DEFAULT_FONT_SIZE }
  let stored = defaults
  try {
    const font = localStorage.getItem(FONT_KEY)
    const mono = localStorage.getItem(MONO_FONT_KEY)
    const size = localStorage.getItem(FONT_SIZE_KEY)
    stored = {
      theme: resolveStoredTheme(localStorage),
      font: isFontId(font) ? font : DEFAULT_FONT,
      monoFont: isMonoFontId(mono) ? mono : DEFAULT_MONO_FONT,
      fontSize: isFontSize(size) ? size : DEFAULT_FONT_SIZE
    }
  } catch {
    // Storage is unavailable: paint the defaults.
  }
  applyAppearance(stored, systemPrefersDark(), false)
}
