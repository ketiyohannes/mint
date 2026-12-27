// The stage's diagram page. Like a diagram's code it is untrusted: it sees no handler and talks
// only with window.postMessage, which the host's relay in its own world passes on.
window.__marker = Math.random().toString(36).slice(2)
window.__got = []
window.__seen = { mousedown: 0, click: 0, contextmenu: 0, keys: [] }
// What the page posts itself comes back to it too; only mint's messages have no source.
addEventListener('message', (e) => {
  if (e.source !== window) window.__got.push(e.data)
})
addEventListener('mousedown', () => window.__seen.mousedown++)
addEventListener('keydown', (e) => window.__seen.keys.push((e.metaKey ? 'M-' : '') + e.key))
window.__say = (m) => window.postMessage(m, '*')
// What learner code might do when mint's message arrives: open a window and follow a link. Nothing
// the learner did is behind it, so neither may open anything.
addEventListener('message', (e) => {
  if (e.source === window || !e.data || JSON.parse(e.data).n !== 2) return
  window.open('https://example.com/on-message-diagram')
  const a = document.createElement('a')
  a.href = 'https://example.com/on-message-link-diagram'
  document.body.appendChild(a)
  a.click()
})
window.__say({ type: 'ready' })
