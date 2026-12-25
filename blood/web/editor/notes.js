// The notes editor view: TipTap with the marks and blocks the notes toolbar offers.
import { Editor } from '@tiptap/core'
import Highlight from '@tiptap/extension-highlight'
import { TaskItem, TaskList } from '@tiptap/extension-list'
import Subscript from '@tiptap/extension-subscript'
import Superscript from '@tiptap/extension-superscript'
import TextAlign from '@tiptap/extension-text-align'
import Typography from '@tiptap/extension-typography'
import StarterKit from '@tiptap/starter-kit'

globalThis.mintNotesEditor = (element, content) =>
  new Editor({
    element,
    content,
    extensions: [StarterKit, Highlight, TaskList, TaskItem.configure({ nested: true }), Subscript, Superscript, TextAlign.configure({ types: ['heading', 'paragraph'] }), Typography]
  })
