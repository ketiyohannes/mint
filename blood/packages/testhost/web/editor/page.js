// The stage's editor page. It keeps what reached it where a test reads it back through the
// driver, and talks to mint the way the editor kind does: through the handler in its own world.
window.__marker = Math.random().toString(36).slice(2)
window.__got = []
window.__seen = { mousedown: 0, click: 0, contextmenu: 0, keys: [] }
addEventListener('message', (e) => window.__got.push(e.data))
addEventListener('mousedown', () => window.__seen.mousedown++)
addEventListener('click', () => window.__seen.click++)
addEventListener('contextmenu', (e) => {
  window.__seen.contextmenu++
  e.preventDefault()
})
addEventListener('keydown', (e) => window.__seen.keys.push((e.metaKey ? 'M-' : '') + e.key))
window.__say = (m) => window.webkit.messageHandlers.mint.postMessage(JSON.stringify(m))
window.__say({ type: 'ready' })
