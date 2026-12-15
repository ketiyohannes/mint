import { useEffect, useImperativeHandle, useRef, type JSX, type Ref } from 'react'
import { EditorView, basicSetup } from 'codemirror'
import { Compartment, EditorState, Prec } from '@codemirror/state'
import { keymap, placeholder as placeholderText } from '@codemirror/view'
import { indentWithTab } from '@codemirror/commands'
import { indentUnit, syntaxHighlighting } from '@codemirror/language'
import { classHighlighter } from '@lezer/highlight'
import type { LanguageId } from '@shared/languages'
import { codeLanguage, indentSize } from '../lib/codeLanguages'

/**
 * Every surface basicSetup draws (caret, selection, search panel, fold marker, tooltips) takes mint's tokens,
 * so the editor follows the palette instead of CodeMirror's built-in light chrome.
 */
const theme = EditorView.theme({
  '&': { fontSize: 'calc(12.5px * var(--text-scale, 1))', backgroundColor: 'var(--surface-2)', color: 'var(--fg)' },
  '.cm-content': { fontFamily: 'var(--font-mono)', caretColor: 'var(--fg)' },
  '.cm-gutters': { backgroundColor: 'var(--surface-2)', color: 'var(--muted)', border: 'none' },
  '.cm-activeLine, .cm-activeLineGutter': { backgroundColor: 'color-mix(in srgb, var(--surface-3) 60%, transparent)' },
  '&.cm-focused': { outline: 'none' },
  '.cm-scroller': { fontFamily: 'var(--font-mono)', lineHeight: '1.55' },
  '.cm-placeholder': { color: 'var(--muted)' },
  '.cm-cursor, .cm-dropCursor': { borderLeftColor: 'var(--fg)' },
  // The full path matches the base theme's focused-selection selector, which would otherwise out-rank this one.
  '&.cm-focused > .cm-scroller > .cm-selectionLayer .cm-selectionBackground, &.cm-focused .cm-selectionBackground, .cm-selectionBackground, .cm-content ::selection': {
    backgroundColor: 'var(--selection)'
  },
  '.cm-selectionMatch': { backgroundColor: 'color-mix(in srgb, var(--accent) 22%, transparent)' },
  '.cm-searchMatch': { backgroundColor: 'var(--highlight)' },
  '.cm-searchMatch.cm-searchMatch-selected': { backgroundColor: 'var(--highlight-strong)' },
  '&.cm-focused .cm-matchingBracket': {
    backgroundColor: 'color-mix(in srgb, var(--accent) 28%, transparent)',
    outline: '1px solid color-mix(in srgb, var(--accent) 55%, transparent)'
  },
  '.cm-panels': { backgroundColor: 'var(--surface)', color: 'var(--fg)', borderColor: 'var(--border)' },
  '.cm-panels.cm-panels-top': { borderBottom: '1px solid var(--border)' },
  '.cm-panels.cm-panels-bottom': { borderTop: '1px solid var(--border)' },
  '.cm-panel.cm-search': { fontFamily: 'var(--font-sans)', fontSize: '12px', padding: '6px 8px' },
  '.cm-panel.cm-search input, .cm-panel.cm-search button, .cm-panel.cm-search label': { fontSize: '12px', color: 'var(--fg)' },
  '.cm-panel.cm-search label': { display: 'inline-flex', alignItems: 'center', gap: '4px', color: 'var(--fg-2)' },
  '.cm-panel.cm-search [name=close]': { color: 'var(--muted)', backgroundColor: 'transparent', border: '0', borderRadius: 'var(--radius-sm)' },
  '.cm-panel.cm-search [name=close]:hover': { color: 'var(--fg)', backgroundColor: 'var(--surface-3)' },
  '.cm-textfield': {
    backgroundColor: 'var(--surface-2)',
    color: 'var(--fg)',
    border: '1px solid var(--border-strong)',
    borderRadius: 'var(--radius-sm)'
  },
  '.cm-button': {
    backgroundImage: 'none',
    backgroundColor: 'var(--surface-3)',
    color: 'var(--fg)',
    border: '1px solid var(--border-strong)',
    borderRadius: 'var(--radius-sm)'
  },
  '.cm-button:active': { backgroundImage: 'none', backgroundColor: 'var(--surface-2)' },
  '.cm-foldPlaceholder': { backgroundColor: 'var(--surface-3)', color: 'var(--fg-2)', border: '1px solid var(--border-strong)' },
  '.cm-tooltip': {
    backgroundColor: 'var(--surface)',
    color: 'var(--fg)',
    border: '1px solid var(--border-strong)',
    boxShadow: 'var(--shadow)'
  },
  '.cm-tooltip-autocomplete > ul > li[aria-selected]': { backgroundColor: 'var(--primary)', color: 'var(--primary-fg)' }
})

interface Props {
  language: LanguageId
  value: string
  onChange: (code: string) => void
  readOnly?: boolean
  /** Mod-Enter: run the code, or send the answer it is part of. */
  onRun?: () => void
  placeholder?: string
  /** Take the caret when the editor appears (a block the learner has just added). */
  autoFocus?: boolean
  testId?: string
  ref?: Ref<CodeEditorHandle>
}

export interface CodeEditorHandle {
  /** Put the caret back in the code. `reveal` also brings the line it is on into view. */
  focus: (reveal?: boolean) => void
}

/** The grammar and the indent step of a language. Colours come from the classes in styles.css (".tok-*"). */
const languageSetup = (id: LanguageId) => [codeLanguage(id) ?? [], indentUnit.of(' '.repeat(indentSize(id)))]

/** A small code editor (CodeMirror 6): exercises in the chat, and code in a lesson's answers. */
export function CodeEditor({ language, value, onChange, readOnly, onRun, placeholder, autoFocus, testId = 'code-editor', ref }: Props): JSX.Element {
  const host = useRef<HTMLDivElement>(null)
  const view = useRef<EditorView | null>(null)
  const callbacks = useRef({ onChange, onRun })
  callbacks.current = { onChange, onRun }
  // Reconfigured in place: changing the language keeps the code, the caret and the undo history.
  const languageSlot = useRef(new Compartment())

  useImperativeHandle(ref, () => ({
    focus: (reveal) => {
      const v = view.current
      if (!v) return
      v.focus()
      if (reveal) v.dispatch({ effects: EditorView.scrollIntoView(v.state.selection.main.head, { y: 'nearest' }) })
    }
  }))

  useEffect(() => {
    const state = EditorState.create({
      doc: value,
      extensions: [
        basicSetup,
        // Above the basic setup's own Mod-Enter (insert a blank line), which would otherwise win.
        Prec.highest(keymap.of([{ key: 'Mod-Enter', run: () => (callbacks.current.onRun?.(), true) }])),
        keymap.of([indentWithTab]),
        languageSlot.current.of(languageSetup(language)),
        syntaxHighlighting(classHighlighter),
        theme,
        placeholder ? placeholderText(placeholder) : [],
        EditorState.readOnly.of(Boolean(readOnly)),
        EditorView.updateListener.of((u) => {
          if (u.docChanged) callbacks.current.onChange(u.state.doc.toString())
        })
      ]
    })
    view.current = new EditorView({ state, parent: host.current! })
    if (autoFocus) view.current.focus()
    return () => {
      view.current?.destroy()
      view.current = null
    }
    // The editor owns its document after mount; external resets and the language go through the effects below.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [readOnly])

  useEffect(() => {
    view.current?.dispatch({ effects: languageSlot.current.reconfigure(languageSetup(language)) })
  }, [language])

  // Replace the document when the value is reset from outside (e.g. "Reset to starter").
  useEffect(() => {
    const v = view.current
    if (v && v.state.doc.toString() !== value) v.dispatch({ changes: { from: 0, to: v.state.doc.length, insert: value } })
  }, [value])

  return <div className="code-editor" ref={host} data-testid={testId} data-language={language} />
}
