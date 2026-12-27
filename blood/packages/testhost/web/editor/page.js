// The stage's editor page. It keeps what reached it where a test reads it back through the
// driver, and talks to mint the way the editor kind does: through the handler in its own world.
window.__marker = Math.random().toString(36).slice(2)
window.__got = []
window.__seen = { mousedown: 0, click: 0, contextmenu: 0, keys: [] }
addEventListener('message', (e) => window.__got.push(e.data))
// What each open document came with, so a close can report it back with `kept`, as the contract
// in editor.blood asks: this page has no caret or undo of its own, so it keeps the ones it got.
const held = new Map()
addEventListener('message', (e) => {
  let m
  try {
    m = JSON.parse(e.data)
  } catch {
    return
  }
  if (m.type === 'open') held.set(m.doc, { anchor: m.anchor, head: m.head, history: m.history })
  if (m.type === 'close' && held.has(m.doc)) {
    window.__say({ type: 'kept', doc: m.doc, ...held.get(m.doc) })
    held.delete(m.doc)
  }
})
addEventListener('mousedown', () => window.__seen.mousedown++)
addEventListener('click', () => window.__seen.click++)
addEventListener('contextmenu', (e) => {
  window.__seen.contextmenu++
  e.preventDefault()
})
addEventListener('keydown', (e) => window.__seen.keys.push((e.metaKey ? 'M-' : '') + e.key))
window.__say = (m) => window.webkit.messageHandlers.mint.postMessage(JSON.stringify(m))
window.__say({ type: 'ready' })
