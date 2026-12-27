// The stage's importer page: mint's own code, which talks to mint through the handler in its own
// world, as the editor does.
window.__marker = Math.random().toString(36).slice(2)
window.__got = []
window.__seen = { mousedown: 0, click: 0, contextmenu: 0, keys: [] }
addEventListener('message', (e) => window.__got.push(e.data))
window.__say = (m) => window.webkit.messageHandlers.mint.postMessage(JSON.stringify(m))
window.__say({ type: 'ready' })
