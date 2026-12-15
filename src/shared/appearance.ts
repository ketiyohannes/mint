/**
 * The one registry of appearance options. The main process stores and
 * validates them and paints the native window chrome from them; the renderer
 * writes the palette tokens onto `:root` and lists them in Settings.
 */

/** Every CSS custom property a palette sets. The renderer writes all of them on each switch, so no stale value survives. */
export const PALETTE_TOKEN_NAMES = [
  '--bg',
  '--bg-sidebar',
  '--surface',
  '--surface-2',
  '--surface-3',
  '--fg',
  '--fg-2',
  '--muted',
  '--border',
  '--border-strong',
  '--primary',
  '--primary-hover',
  '--primary-soft',
  '--primary-fg',
  '--accent',
  '--ring',
  '--ok',
  '--ok-soft',
  '--warn',
  '--warn-soft',
  '--danger',
  '--danger-soft',
  '--highlight',
  '--highlight-strong',
  '--thread-underline',
  '--note-color',
  '--selection',
  '--scroll-thumb',
  '--scroll-thumb-hover',
  '--code-keyword',
  '--code-string',
  '--code-number',
  '--code-type',
  '--code-name',
  '--code-atom',
  '--code-builtin'
] as const

export type PaletteTokenName = (typeof PALETTE_TOKEN_NAMES)[number]

interface PaletteDef {
  readonly id: string
  readonly label: string
  readonly appearance: 'light' | 'dark'
  readonly tokens: Readonly<Record<PaletteTokenName, string>>
}

/**
 * Concrete palettes. Each meets WCAG AA wherever its colours are drawn: body
 * text 7:1 or more on the canvas, cards and sidebar; secondary text 4.5:1 or
 * more on every surface; primary, accent and status colours 4.5:1 or more on
 * the canvas and cards; `--primary-fg` 4.5:1 or more on the primary fill and
 * on the question and note pins; syntax colours, body and secondary text 4.5:1
 * or more on `--surface-2` and on the editor's active line over it; status
 * colours 4.5:1 or more on their soft tint over the canvas and both card
 * surfaces.
 */
export const PALETTES = [
  {
    id: 'light',
    label: 'Light',
    appearance: 'light',
    tokens: {
      '--bg': '#f6f6f4',
      '--bg-sidebar': '#efefec',
      '--surface': '#ffffff',
      '--surface-2': '#f4f4f2',
      '--surface-3': '#eaeae7',
      '--fg': '#161616',
      '--fg-2': '#4b4b48',
      '--muted': '#666661',
      '--border': '#e2e2e0',
      '--border-strong': '#d2d2d0',
      '--primary': '#161616',
      '--primary-hover': '#000000',
      '--primary-soft': 'rgba(22, 22, 22, 0.06)',
      '--primary-fg': '#ffffff',
      '--accent': '#4c5c7d',
      '--ring': 'rgba(22, 22, 22, 0.52)',
      '--ok': '#2e6b4a',
      '--ok-soft': '#eaf0ed',
      '--warn': '#8c5b10',
      '--warn-soft': '#f4efe7',
      '--danger': '#b03a30',
      '--danger-soft': '#f8edec',
      '--highlight': 'rgba(255, 214, 0, 0.32)',
      '--highlight-strong': 'rgba(255, 214, 0, 0.54)',
      '--thread-underline': '#8a5a0c',
      '--note-color': '#4a6fc4',
      '--selection': 'rgba(74, 111, 196, 0.2)',
      '--scroll-thumb': 'rgba(22, 22, 22, 0.17)',
      '--scroll-thumb-hover': 'rgba(22, 22, 22, 0.38)',
      '--code-keyword': '#8a3fa0',
      '--code-string': '#2e6b4a',
      '--code-number': '#8c5b10',
      '--code-type': '#3a62b5',
      '--code-name': '#1e5a8c',
      '--code-atom': '#b03a30',
      '--code-builtin': '#7d5a12'
    }
  },
  {
    id: 'paper',
    label: 'Paper',
    appearance: 'light',
    tokens: {
      '--bg': '#ffffff',
      '--bg-sidebar': '#f5f5f4',
      '--surface': '#ffffff',
      '--surface-2': '#f5f5f4',
      '--surface-3': '#e9e9e7',
      '--fg': '#0e0e0e',
      '--fg-2': '#444444',
      '--muted': '#666666',
      '--border': '#e9e9e9',
      '--border-strong': '#d8d8d8',
      '--primary': '#0e0e0e',
      '--primary-hover': '#000000',
      '--primary-soft': 'rgba(14, 14, 14, 0.06)',
      '--primary-fg': '#ffffff',
      '--accent': '#3b5998',
      '--ring': 'rgba(14, 14, 14, 0.56)',
      '--ok': '#216640',
      '--ok-soft': '#e9f0ec',
      '--warn': '#8a5600',
      '--warn-soft': '#f3eee6',
      '--danger': '#b42b2b',
      '--danger-soft': '#f8ecec',
      '--highlight': 'rgba(255, 214, 0, 0.32)',
      '--highlight-strong': 'rgba(255, 214, 0, 0.54)',
      '--thread-underline': '#8a5a0c',
      '--note-color': '#3b5998',
      '--selection': 'rgba(59, 89, 152, 0.2)',
      '--scroll-thumb': 'rgba(14, 14, 14, 0.17)',
      '--scroll-thumb-hover': 'rgba(14, 14, 14, 0.38)',
      '--code-keyword': '#8a3fa0',
      '--code-string': '#216640',
      '--code-number': '#8a5600',
      '--code-type': '#3a5fb0',
      '--code-name': '#1e5a8c',
      '--code-atom': '#b42b2b',
      '--code-builtin': '#74540f'
    }
  },
  {
    id: 'sepia',
    label: 'Sepia',
    appearance: 'light',
    tokens: {
      '--bg': '#f4eee1',
      '--bg-sidebar': '#ebe3d2',
      '--surface': '#fbf7ee',
      '--surface-2': '#f1e9d9',
      '--surface-3': '#e6dcc8',
      '--fg': '#2b2118',
      '--fg-2': '#584635',
      '--muted': '#705e4c',
      '--border': '#e2dccf',
      '--border-strong': '#d4cdc1',
      '--primary': '#3a2b1d',
      '--primary-hover': '#24190f',
      '--primary-soft': 'rgba(58, 43, 29, 0.06)',
      '--primary-fg': '#fbf7ee',
      '--accent': '#824e1f',
      '--ring': 'rgba(58, 43, 29, 0.52)',
      '--ok': '#336640',
      '--ok-soft': '#e7e9dd',
      '--warn': '#8a530c',
      '--warn-soft': '#f0e7d7',
      '--danger': '#a83c2e',
      '--danger-soft': '#f4e6dd',
      '--highlight': 'rgba(235, 186, 62, 0.32)',
      '--highlight-strong': 'rgba(235, 186, 62, 0.54)',
      '--thread-underline': '#8a5a12',
      '--note-color': '#46669c',
      '--selection': 'rgba(70, 102, 156, 0.2)',
      '--scroll-thumb': 'rgba(43, 33, 24, 0.17)',
      '--scroll-thumb-hover': 'rgba(43, 33, 24, 0.38)',
      '--code-keyword': '#853d7d',
      '--code-string': '#336640',
      '--code-number': '#8a530c',
      '--code-type': '#3b5c91',
      '--code-name': '#265678',
      '--code-atom': '#a83c2e',
      '--code-builtin': '#7d5514'
    }
  },
  {
    id: 'mint',
    label: 'Mint',
    appearance: 'light',
    tokens: {
      '--bg': '#f1f5f2',
      '--bg-sidebar': '#e7eee9',
      '--surface': '#fafcfa',
      '--surface-2': '#edf3ef',
      '--surface-3': '#e1eae4',
      '--fg': '#16261f',
      '--fg-2': '#3d564a',
      '--muted': '#526b5f',
      '--border': '#dde2df',
      '--border-strong': '#ced4d0',
      '--primary': '#1e4a38',
      '--primary-hover': '#143628',
      '--primary-soft': 'rgba(30, 74, 56, 0.06)',
      '--primary-fg': '#f7fbf8',
      '--accent': '#266e50',
      '--ring': 'rgba(30, 74, 56, 0.54)',
      '--ok': '#226647',
      '--ok-soft': '#e4ede8',
      '--warn': '#845910',
      '--warn-soft': '#eeece3',
      '--danger': '#a83d35',
      '--danger-soft': '#f3ebe8',
      '--highlight': 'rgba(242, 206, 56, 0.32)',
      '--highlight-strong': 'rgba(242, 206, 56, 0.54)',
      '--thread-underline': '#85590e',
      '--note-color': '#366a8f',
      '--selection': 'rgba(54, 106, 143, 0.2)',
      '--scroll-thumb': 'rgba(22, 38, 31, 0.17)',
      '--scroll-thumb-hover': 'rgba(22, 38, 31, 0.38)',
      '--code-keyword': '#774196',
      '--code-string': '#226647',
      '--code-number': '#845910',
      '--code-type': '#2c5e8a',
      '--code-name': '#1f5c63',
      '--code-atom': '#a83d35',
      '--code-builtin': '#6e5a16'
    }
  },
  {
    id: 'slate',
    label: 'Slate',
    appearance: 'light',
    tokens: {
      '--bg': '#eef2f7',
      '--bg-sidebar': '#e4eaf2',
      '--surface': '#f8fafd',
      '--surface-2': '#e9eff6',
      '--surface-3': '#dde5f0',
      '--fg': '#192230',
      '--fg-2': '#425166',
      '--muted': '#53647a',
      '--border': '#dbdfe5',
      '--border-strong': '#ccd1d7',
      '--primary': '#233754',
      '--primary-hover': '#16263c',
      '--primary-soft': 'rgba(35, 55, 84, 0.06)',
      '--primary-fg': '#f8fafd',
      '--accent': '#3b5d8c',
      '--ring': 'rgba(35, 55, 84, 0.54)',
      '--ok': '#2a664b',
      '--ok-soft': '#e3ebeb',
      '--warn': '#885a10',
      '--warn-soft': '#edeae5',
      '--danger': '#ad3b37',
      '--danger-soft': '#f1e9eb',
      '--highlight': 'rgba(247, 210, 62, 0.32)',
      '--highlight-strong': 'rgba(247, 210, 62, 0.54)',
      '--thread-underline': '#865a0e',
      '--note-color': '#3d63ad',
      '--selection': 'rgba(61, 99, 173, 0.2)',
      '--scroll-thumb': 'rgba(25, 34, 48, 0.17)',
      '--scroll-thumb-hover': 'rgba(25, 34, 48, 0.38)',
      '--code-keyword': '#7e40a1',
      '--code-string': '#2a664b',
      '--code-number': '#885a10',
      '--code-type': '#335ca8',
      '--code-name': '#1e578a',
      '--code-atom': '#ad3b37',
      '--code-builtin': '#785816'
    }
  },
  {
    id: 'rose',
    label: 'Rose',
    appearance: 'light',
    tokens: {
      '--bg': '#faf4ed',
      '--bg-sidebar': '#f2e9e1',
      '--surface': '#fffaf3',
      '--surface-2': '#f4ede8',
      '--surface-3': '#eae0d8',
      '--fg': '#46415c',
      '--fg-2': '#544e6e',
      '--muted': '#655d7a',
      '--border': '#eae4e0',
      '--border-strong': '#ddd7d6',
      '--primary': '#575279',
      '--primary-hover': '#3e3a59',
      '--primary-soft': 'rgba(87, 82, 121, 0.06)',
      '--primary-fg': '#fffaf3',
      '--accent': '#9c4d5b',
      '--ring': 'rgba(87, 82, 121, 0.52)',
      '--ok': '#286983',
      '--ok-soft': '#eaece8',
      '--warn': '#945b18',
      '--warn-soft': '#f4eadd',
      '--danger': '#b43c5e',
      '--danger-soft': '#f8e9e6',
      '--highlight': 'rgba(234, 157, 52, 0.32)',
      '--highlight-strong': 'rgba(234, 157, 52, 0.54)',
      '--thread-underline': '#8c5716',
      '--note-color': '#2f6f7c',
      '--selection': 'rgba(47, 111, 124, 0.2)',
      '--scroll-thumb': 'rgba(70, 65, 92, 0.17)',
      '--scroll-thumb-hover': 'rgba(70, 65, 92, 0.38)',
      '--code-keyword': '#745299',
      '--code-string': '#286983',
      '--code-number': '#8e5514',
      '--code-type': '#2f6f7c',
      '--code-name': '#575279',
      '--code-atom': '#b43c5e',
      '--code-builtin': '#8a5a2a'
    }
  },
  {
    id: 'sand',
    label: 'Solarized',
    appearance: 'light',
    tokens: {
      '--bg': '#fdf6e3',
      '--bg-sidebar': '#eee8d5',
      '--surface': '#fffbf0',
      '--surface-2': '#f5efdc',
      '--surface-3': '#e9e2ce',
      '--fg': '#2d3c42',
      '--fg-2': '#43535a',
      '--muted': '#526368',
      '--border': '#eae5d5',
      '--border-strong': '#dcd8c9',
      '--primary': '#073642',
      '--primary-hover': '#002b36',
      '--primary-soft': 'rgba(7, 54, 66, 0.06)',
      '--primary-fg': '#fdf6e3',
      '--accent': '#1e6e8a',
      '--ring': 'rgba(7, 54, 66, 0.54)',
      '--ok': '#4f6e00',
      '--ok-soft': '#ededd8',
      '--warn': '#8c6100',
      '--warn-soft': '#f4ecd8',
      '--danger': '#bd2f2d',
      '--danger-soft': '#f9e9de',
      '--highlight': 'rgba(181, 137, 0, 0.32)',
      '--highlight-strong': 'rgba(181, 137, 0, 0.54)',
      '--thread-underline': '#7f5a00',
      '--note-color': '#1f659a',
      '--selection': 'rgba(31, 101, 154, 0.2)',
      '--scroll-thumb': 'rgba(45, 60, 66, 0.17)',
      '--scroll-thumb-hover': 'rgba(45, 60, 66, 0.38)',
      '--code-keyword': '#b1306f',
      '--code-string': '#1e6e64',
      '--code-number': '#825900',
      '--code-type': '#2268a8',
      '--code-name': '#4f5fa8',
      '--code-atom': '#bd2f2d',
      '--code-builtin': '#9a4a12'
    }
  },
  {
    id: 'dark',
    label: 'Dark',
    appearance: 'dark',
    tokens: {
      '--bg': '#111111',
      '--bg-sidebar': '#0c0c0c',
      '--surface': '#171717',
      '--surface-2': '#1b1b1b',
      '--surface-3': '#242424',
      '--fg': '#e7e7e5',
      '--fg-2': '#b0b0ad',
      '--muted': '#8c8c88',
      '--border': '#222222',
      '--border-strong': '#2f2f2f',
      '--primary': '#e7e7e5',
      '--primary-hover': '#ffffff',
      '--primary-soft': 'rgba(231, 231, 229, 0.08)',
      '--primary-fg': '#111111',
      '--accent': '#99a9cc',
      '--ring': 'rgba(231, 231, 229, 0.6)',
      '--ok': '#8ec4a2',
      '--ok-soft': 'rgba(142, 196, 162, 0.12)',
      '--warn': '#dfb362',
      '--warn-soft': 'rgba(223, 179, 98, 0.13)',
      '--danger': '#ec857a',
      '--danger-soft': 'rgba(236, 133, 122, 0.14)',
      '--highlight': 'rgba(255, 214, 0, 0.22)',
      '--highlight-strong': 'rgba(255, 214, 0, 0.4)',
      '--thread-underline': '#dfb362',
      '--note-color': '#8aa4e8',
      '--selection': 'rgba(138, 164, 232, 0.28)',
      '--scroll-thumb': 'rgba(231, 231, 229, 0.15)',
      '--scroll-thumb-hover': 'rgba(231, 231, 229, 0.34)',
      '--code-keyword': '#c79be6',
      '--code-string': '#8ec4a2',
      '--code-number': '#dfb362',
      '--code-type': '#8aa4e8',
      '--code-name': '#9cc4f0',
      '--code-atom': '#ec857a',
      '--code-builtin': '#d3bb82'
    }
  },
  {
    id: 'midnight',
    label: 'Midnight',
    appearance: 'dark',
    tokens: {
      '--bg': '#07080a',
      '--bg-sidebar': '#040507',
      '--surface': '#0f1116',
      '--surface-2': '#151821',
      '--surface-3': '#1e2230',
      '--fg': '#eef0f4',
      '--fg-2': '#aeb4c2',
      '--muted': '#878e9e',
      '--border': '#191b1d',
      '--border-strong': '#27282b',
      '--primary': '#eef0f4',
      '--primary-hover': '#ffffff',
      '--primary-soft': 'rgba(238, 240, 244, 0.08)',
      '--primary-fg': '#07080a',
      '--accent': '#7ea8f8',
      '--ring': 'rgba(126, 168, 248, 0.65)',
      '--ok': '#78cf9e',
      '--ok-soft': 'rgba(120, 207, 158, 0.12)',
      '--warn': '#e6b85c',
      '--warn-soft': 'rgba(230, 184, 92, 0.13)',
      '--danger': '#f27d83',
      '--danger-soft': 'rgba(242, 125, 131, 0.14)',
      '--highlight': 'rgba(255, 214, 0, 0.22)',
      '--highlight-strong': 'rgba(255, 214, 0, 0.4)',
      '--thread-underline': '#e6b85c',
      '--note-color': '#7ea8f8',
      '--selection': 'rgba(126, 168, 248, 0.28)',
      '--scroll-thumb': 'rgba(238, 240, 244, 0.15)',
      '--scroll-thumb-hover': 'rgba(238, 240, 244, 0.34)',
      '--code-keyword': '#c49bff',
      '--code-string': '#78cf9e',
      '--code-number': '#e6b85c',
      '--code-type': '#7ec8f8',
      '--code-name': '#9ab8ff',
      '--code-atom': '#f27d83',
      '--code-builtin': '#e2c48a'
    }
  },
  {
    id: 'espresso',
    label: 'Espresso',
    appearance: 'dark',
    tokens: {
      '--bg': '#1b1815',
      '--bg-sidebar': '#14120f',
      '--surface': '#231f1b',
      '--surface-2': '#29241f',
      '--surface-3': '#332d27',
      '--fg': '#e9e0d4',
      '--fg-2': '#baa996',
      '--muted': '#a69582',
      '--border': '#2b2824',
      '--border-strong': '#383430',
      '--primary': '#e9d5b8',
      '--primary-hover': '#f7ead7',
      '--primary-soft': 'rgba(233, 213, 184, 0.08)',
      '--primary-fg': '#1b1815',
      '--accent': '#d4a464',
      '--ring': 'rgba(233, 213, 184, 0.6)',
      '--ok': '#9cc286',
      '--ok-soft': 'rgba(156, 194, 134, 0.12)',
      '--warn': '#e4b566',
      '--warn-soft': 'rgba(228, 181, 102, 0.13)',
      '--danger': '#eb897a',
      '--danger-soft': 'rgba(235, 137, 122, 0.14)',
      '--highlight': 'rgba(235, 186, 62, 0.22)',
      '--highlight-strong': 'rgba(235, 186, 62, 0.4)',
      '--thread-underline': '#e4b566',
      '--note-color': '#88a9d9',
      '--selection': 'rgba(136, 169, 217, 0.28)',
      '--scroll-thumb': 'rgba(233, 224, 212, 0.15)',
      '--scroll-thumb-hover': 'rgba(233, 224, 212, 0.34)',
      '--code-keyword': '#d898b6',
      '--code-string': '#a7c080',
      '--code-number': '#e0b063',
      '--code-type': '#87b4c9',
      '--code-name': '#9bc4b5',
      '--code-atom': '#eb897a',
      '--code-builtin': '#e3c283'
    }
  },
  {
    id: 'nord',
    label: 'Nord',
    appearance: 'dark',
    tokens: {
      '--bg': '#242933',
      '--bg-sidebar': '#1e222a',
      '--surface': '#2e3440',
      '--surface-2': '#343b49',
      '--surface-3': '#3e4656',
      '--fg': '#e5e9f0',
      '--fg-2': '#c3cddd',
      '--muted': '#abb7cb',
      '--border': '#333842',
      '--border-strong': '#3f444d',
      '--primary': '#d8dee9',
      '--primary-hover': '#eceff4',
      '--primary-soft': 'rgba(216, 222, 233, 0.08)',
      '--primary-fg': '#242933',
      '--accent': '#88c0d0',
      '--ring': 'rgba(136, 192, 208, 0.65)',
      '--ok': '#afc999',
      '--ok-soft': 'rgba(175, 201, 153, 0.12)',
      '--warn': '#ebcb8b',
      '--warn-soft': 'rgba(235, 203, 139, 0.13)',
      '--danger': '#f4a3ab',
      '--danger-soft': 'rgba(244, 163, 171, 0.12)',
      '--highlight': 'rgba(235, 203, 139, 0.22)',
      '--highlight-strong': 'rgba(235, 203, 139, 0.4)',
      '--thread-underline': '#ebcb8b',
      '--note-color': '#81a1c1',
      '--selection': 'rgba(129, 161, 193, 0.28)',
      '--scroll-thumb': 'rgba(229, 233, 240, 0.15)',
      '--scroll-thumb-hover': 'rgba(229, 233, 240, 0.34)',
      '--code-keyword': '#cbaac6',
      '--code-string': '#a3be8c',
      '--code-number': '#ebcb8b',
      '--code-type': '#88c0d0',
      '--code-name': '#8fbcbb',
      '--code-atom': '#e6a48c',
      '--code-builtin': '#e5c687'
    }
  },
  {
    id: 'forest',
    label: 'Forest',
    appearance: 'dark',
    tokens: {
      '--bg': '#0f1714',
      '--bg-sidebar': '#0a100e',
      '--surface': '#15211c',
      '--surface-2': '#1a2822',
      '--surface-3': '#22332b',
      '--fg': '#dde9e2',
      '--fg-2': '#a4bcb0',
      '--muted': '#829d8f',
      '--border': '#1f2824',
      '--border-strong': '#2c3431',
      '--primary': '#c9e4d5',
      '--primary-hover': '#e3f4ea',
      '--primary-soft': 'rgba(201, 228, 213, 0.08)',
      '--primary-fg': '#0f1714',
      '--accent': '#78c49c',
      '--ring': 'rgba(120, 196, 156, 0.62)',
      '--ok': '#84cfa8',
      '--ok-soft': 'rgba(132, 207, 168, 0.12)',
      '--warn': '#dfb86e',
      '--warn-soft': 'rgba(223, 184, 110, 0.13)',
      '--danger': '#ec8d82',
      '--danger-soft': 'rgba(236, 141, 130, 0.14)',
      '--highlight': 'rgba(235, 206, 84, 0.22)',
      '--highlight-strong': 'rgba(235, 206, 84, 0.4)',
      '--thread-underline': '#dfb86e',
      '--note-color': '#7eb2d6',
      '--selection': 'rgba(126, 178, 214, 0.28)',
      '--scroll-thumb': 'rgba(221, 233, 226, 0.15)',
      '--scroll-thumb-hover': 'rgba(221, 233, 226, 0.34)',
      '--code-keyword': '#c39ee0',
      '--code-string': '#84cfa8',
      '--code-number': '#dfb86e',
      '--code-type': '#7ec2cf',
      '--code-name': '#95d1b8',
      '--code-atom': '#ec8d82',
      '--code-builtin': '#d7c085'
    }
  },
  {
    id: 'dusk',
    label: 'Dusk',
    appearance: 'dark',
    tokens: {
      '--bg': '#171824',
      '--bg-sidebar': '#11121c',
      '--surface': '#1f2131',
      '--surface-2': '#25273a',
      '--surface-3': '#2e3148',
      '--fg': '#e2e4f3',
      '--fg-2': '#b1b6d4',
      '--muted': '#979ebf',
      '--border': '#272835',
      '--border-strong': '#333541',
      '--primary': '#d5d9f5',
      '--primary-hover': '#eceeff',
      '--primary-soft': 'rgba(213, 217, 245, 0.08)',
      '--primary-fg': '#171824',
      '--accent': '#a99af5',
      '--ring': 'rgba(169, 154, 245, 0.65)',
      '--ok': '#8ccfa9',
      '--ok-soft': 'rgba(140, 207, 169, 0.12)',
      '--warn': '#e5be76',
      '--warn-soft': 'rgba(229, 190, 118, 0.13)',
      '--danger': '#ef8997',
      '--danger-soft': 'rgba(239, 137, 151, 0.14)',
      '--highlight': 'rgba(242, 206, 86, 0.22)',
      '--highlight-strong': 'rgba(242, 206, 86, 0.4)',
      '--thread-underline': '#e5be76',
      '--note-color': '#8ab0f2',
      '--selection': 'rgba(138, 176, 242, 0.28)',
      '--scroll-thumb': 'rgba(226, 228, 243, 0.15)',
      '--scroll-thumb-hover': 'rgba(226, 228, 243, 0.34)',
      '--code-keyword': '#bb9af7',
      '--code-string': '#9ece6a',
      '--code-number': '#e0af68',
      '--code-type': '#7dcfff',
      '--code-name': '#7aa2f7',
      '--code-atom': '#f7768e',
      '--code-builtin': '#e0c285'
    }
  },
  {
    id: 'plum',
    label: 'Rosé Pine',
    appearance: 'dark',
    tokens: {
      '--bg': '#232136',
      '--bg-sidebar': '#1c1a2c',
      '--surface': '#2a273f',
      '--surface-2': '#312e48',
      '--surface-3': '#393552',
      '--fg': '#e0def4',
      '--fg-2': '#c2bedc',
      '--muted': '#a39ec4',
      '--border': '#323045',
      '--border-strong': '#3d3b51',
      '--primary': '#ea9a97',
      '--primary-hover': '#f5bebc',
      '--primary-soft': 'rgba(234, 154, 151, 0.08)',
      '--primary-fg': '#232136',
      '--accent': '#c4a7e7',
      '--ring': 'rgba(196, 167, 231, 0.65)',
      '--ok': '#9ccfd8',
      '--ok-soft': 'rgba(156, 207, 216, 0.12)',
      '--warn': '#f6c177',
      '--warn-soft': 'rgba(246, 193, 119, 0.13)',
      '--danger': '#f698b3',
      '--danger-soft': 'rgba(246, 152, 179, 0.12)',
      '--highlight': 'rgba(246, 193, 119, 0.22)',
      '--highlight-strong': 'rgba(246, 193, 119, 0.4)',
      '--thread-underline': '#f6c177',
      '--note-color': '#9ccfd8',
      '--selection': 'rgba(156, 207, 216, 0.28)',
      '--scroll-thumb': 'rgba(224, 222, 244, 0.15)',
      '--scroll-thumb-hover': 'rgba(224, 222, 244, 0.34)',
      '--code-keyword': '#c4a7e7',
      '--code-string': '#f6c177',
      '--code-number': '#ea9a97',
      '--code-type': '#9ccfd8',
      '--code-name': '#7fb8d0',
      '--code-atom': '#f085a3',
      '--code-builtin': '#e0c79a'
    }
  }
] as const satisfies readonly PaletteDef[]

export type PaletteId = (typeof PALETTES)[number]['id']
export type ThemePref = 'system' | PaletteId

export interface PaletteOption {
  readonly id: PaletteId
  readonly label: string
  readonly appearance: 'light' | 'dark'
  readonly tokens: Readonly<Record<PaletteTokenName, string>>
}

export const LIGHT_PALETTES: readonly PaletteOption[] = PALETTES.filter((p) => p.appearance === 'light')
export const DARK_PALETTES: readonly PaletteOption[] = PALETTES.filter((p) => p.appearance === 'dark')

export const DEFAULT_THEME: ThemePref = 'light'

const PALETTE_BY_ID: ReadonlyMap<string, PaletteOption> = new Map(PALETTES.map((p) => [p.id, p]))

export function isPaletteId(value: unknown): value is PaletteId {
  return typeof value === 'string' && PALETTE_BY_ID.has(value)
}

export function isThemePref(value: unknown): value is ThemePref {
  return value === 'system' || isPaletteId(value)
}

export function getPalette(id: PaletteId): PaletteOption {
  return PALETTE_BY_ID.get(id) ?? PALETTES[0]
}

/** The concrete palette a preference shows: 'system' follows the OS between Light and Dark. */
export function resolvePalette(pref: ThemePref, systemDark: boolean): PaletteOption {
  if (pref === 'system') return getPalette(systemDark ? 'dark' : 'light')
  return getPalette(pref)
}

interface FontDef {
  readonly id: string
  readonly label: string
  readonly note: string
  readonly stack: string
}

export const FONTS = [
  { id: 'geist', label: 'Geist', note: 'Geometric sans', stack: "'Geist Variable', -apple-system, BlinkMacSystemFont, 'Segoe UI', system-ui, sans-serif" },
  { id: 'inter', label: 'Inter', note: 'Clean UI sans', stack: "'Inter Variable', -apple-system, BlinkMacSystemFont, 'Segoe UI', system-ui, sans-serif" },
  { id: 'atkinson', label: 'Atkinson', note: 'High legibility', stack: "'Atkinson Hyperlegible Next Variable', -apple-system, BlinkMacSystemFont, 'Segoe UI', system-ui, sans-serif" },
  { id: 'newsreader', label: 'Newsreader', note: 'Editorial serif', stack: "'Newsreader Variable', Georgia, 'Times New Roman', serif" },
  { id: 'literata', label: 'Literata', note: 'Book serif', stack: "'Literata Variable', Georgia, 'Times New Roman', serif" },
  { id: 'system', label: 'System', note: 'Native OS font', stack: "-apple-system, BlinkMacSystemFont, 'Segoe UI', system-ui, sans-serif" }
] as const satisfies readonly FontDef[]

export const MONO_FONTS = [
  { id: 'geist-mono', label: 'Geist Mono', note: 'Default mono', stack: "'Geist Mono Variable', ui-monospace, 'SF Mono', Menlo, Consolas, monospace" },
  { id: 'jetbrains-mono', label: 'JetBrains Mono', note: 'Tall x-height', stack: "'JetBrains Mono Variable', ui-monospace, 'SF Mono', Menlo, Consolas, monospace" },
  { id: 'fira-code', label: 'Fira Code', note: 'Coding ligatures', stack: "'Fira Code Variable', ui-monospace, 'SF Mono', Menlo, Consolas, monospace" },
  { id: 'system-mono', label: 'System', note: 'Native mono', stack: "ui-monospace, 'SF Mono', Menlo, Consolas, monospace" }
] as const satisfies readonly FontDef[]

export const FONT_SIZES = [
  { id: 'sm', label: 'Small', scale: 0.92 },
  { id: 'md', label: 'Default', scale: 1 },
  { id: 'lg', label: 'Large', scale: 1.12 },
  { id: 'xl', label: 'Extra large', scale: 1.24 }
] as const satisfies readonly { readonly id: string; readonly label: string; readonly scale: number }[]

export type FontId = (typeof FONTS)[number]['id']
export type MonoFontId = (typeof MONO_FONTS)[number]['id']
export type FontSize = (typeof FONT_SIZES)[number]['id']

export interface FontOption<Id extends string> {
  readonly id: Id
  readonly label: string
  readonly note: string
  readonly stack: string
}

export interface FontSizeOption {
  readonly id: FontSize
  readonly label: string
  readonly scale: number
}

export const DEFAULT_FONT: FontId = 'geist'
export const DEFAULT_MONO_FONT: MonoFontId = 'geist-mono'
export const DEFAULT_FONT_SIZE: FontSize = 'md'

export function isFontId(value: unknown): value is FontId {
  return FONTS.some((f) => f.id === value)
}

export function isMonoFontId(value: unknown): value is MonoFontId {
  return MONO_FONTS.some((f) => f.id === value)
}

export function isFontSize(value: unknown): value is FontSize {
  return FONT_SIZES.some((s) => s.id === value)
}

export function getFont(id: FontId): FontOption<FontId> {
  return FONTS.find((f) => f.id === id) ?? FONTS[0]
}

export function getMonoFont(id: MonoFontId): FontOption<MonoFontId> {
  return MONO_FONTS.find((f) => f.id === id) ?? MONO_FONTS[0]
}

export function getFontSize(id: FontSize): FontSizeOption {
  return FONT_SIZES.find((s) => s.id === id) ?? FONT_SIZES[1]
}
