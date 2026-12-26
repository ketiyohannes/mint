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
window.__say({ type: 'ready' })
