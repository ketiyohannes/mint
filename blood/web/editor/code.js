// The code editor view: CodeMirror with the languages mint's exercises and answers use.
import { indentWithTab } from '@codemirror/commands'
import { cpp } from '@codemirror/lang-cpp'
import { go } from '@codemirror/lang-go'
import { java } from '@codemirror/lang-java'
import { javascript } from '@codemirror/lang-javascript'
import { python } from '@codemirror/lang-python'
import { rust } from '@codemirror/lang-rust'
import { keymap } from '@codemirror/view'
import { EditorView, basicSetup } from 'codemirror'

const LANGUAGES = { cpp, go, java, javascript, python, rust }

globalThis.mintCodeEditor = (parent, doc, language) => new EditorView({ parent, doc, extensions: [basicSetup, keymap.of([indentWithTab]), ...(LANGUAGES[language] ? [LANGUAGES[language]()] : [])] })
