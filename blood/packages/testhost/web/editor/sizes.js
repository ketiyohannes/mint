// Loaded first, so a test can see every size the page was laid out at, not only the last. The
// window is never shown, so the page gets no resize events and its timers are slowed: instead a
// message loop reads the size between each of WebKit's tasks, until the page has kept the first
// size it was given after loading for a while, or for at most 10 s.
window.__sizes = []
const start = performance.now()
let changed = 0
const note = () => {
  const s = innerWidth + 'x' + innerHeight
  if (window.__sizes[window.__sizes.length - 1] === s) return
  window.__sizes.push(s)
  if (window.__sizes.length > 1) changed = performance.now()
}
const loop = new MessageChannel()
loop.port1.onmessage = () => {
  note()
  const now = performance.now()
  if (changed ? now - changed < 500 : now - start < 10000) loop.port2.postMessage(0)
}
note()
loop.port2.postMessage(0)
