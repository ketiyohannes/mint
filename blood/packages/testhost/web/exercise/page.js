// The stage's exercise page. Like learner code it is untrusted: it sees no handler and talks
// only with window.postMessage, which the host's relay in its own world passes on.
window.__marker = Math.random().toString(36).slice(2)
window.__got = []
window.__seen = { mousedown: 0, click: 0, contextmenu: 0, keys: [] }
addEventListener('message', (e) => {
  if (e.source !== window) window.__got.push(e.data)
})
window.__say = (m) => window.postMessage(m, '*')
window.__say({ type: 'ready' })
