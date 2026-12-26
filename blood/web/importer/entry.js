// The importer view's code: Word files and web pages become HTML the native side splits into
// blocks. It runs in a hidden web view with no network, so it gets bytes and gives back text.
import { Readability } from '@mozilla/readability'
import mammoth from 'mammoth'

globalThis.mintImporter = {
  async docx(bytes) {
    const { value, messages } = await mammoth.convertToHtml({ arrayBuffer: bytes.buffer ?? bytes })
    return { html: value, warnings: messages.map((m) => m.message) }
  },
  page(html, url) {
    const doc = new DOMParser().parseFromString(html, 'text/html')
    const base = doc.createElement('base')
    base.href = url
    doc.head.append(base)
    const article = new Readability(doc).parse()
    return article && { title: article.title, html: article.content, text: article.textContent }
  }
}
