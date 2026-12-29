// Just enough of a browser for the modules to load, and a stand-in for the TV's player that is as strict as the real one.
const kept = new Map()
globalThis.window = Object.assign(globalThis, { innerWidth: 1920, innerHeight: 1080 })
globalThis.VERSION = 'test'
globalThis.localStorage = { getItem: (k) => (kept.has(k) ? kept.get(k) : null), setItem: (k, v) => kept.set(k, String(v)), removeItem: (k) => kept.delete(k) }
class FakeElement {
  constructor(name = 'div') { this.tagName = name.toUpperCase(); this.style = { setProperty() {} }; this.children = []; this.parentNode = null; this.className = ''; this.offsetTop = 0; this.offsetLeft = 0; this.offsetWidth = 100; this.offsetHeight = 100 }
  get classList() {
    const list = () => this.className.split(' ').filter(Boolean), set = (l) => { this.className = l.join(' ') }
    const can = { add: (...n) => set([...new Set(list().concat(n))]), remove: (...n) => set(list().filter((x) => !n.includes(x))), contains: (n) => list().includes(n), toggle: (n, on = !can.contains(n)) => (on ? can.add(n) : can.remove(n)) }
    return can
  }
  get firstChild() { return this.children[0] || null }
  get isConnected() { return !!this.parentNode }
  set textContent(words) { this.children.forEach((x) => { x.parentNode = null }); this.children = []; this.words = words }
  appendChild(el) { return this.insertBefore(el, null) }
  insertBefore(el, before) { if (el.remove) el.remove(); const at = before ? this.children.indexOf(before) : -1; this.children.splice(at < 0 ? this.children.length : at, 0, el); el.parentNode = this; return el }
  replaceChild(el, old) { this.insertBefore(el, old); old.remove(); return old }
  querySelectorAll() { return [] }
  addEventListener() {}
  remove() { if (this.parentNode) this.parentNode.children.splice(this.parentNode.children.indexOf(this), 1); this.parentNode = null }
  getBoundingClientRect() { return { left: 0, top: 0, width: 100, height: 100 } }
  getContext() { return new Proxy({}, { get: (x, k) => (k === 'createLinearGradient' ? () => ({ addColorStop() {} }) : () => {}), set: () => true }) }
  setAttribute() {}
  focus() {}
  blur() {}
  play() {}
  pause() {}
  load() {}
  removeAttribute() {}
}
const element = (name) => new FakeElement(name)
globalThis.document = { getElementById: element, createElement: element, createElementNS: (_, name) => element(name), createTextNode: (words) => Object.assign(element(), { words }), documentElement: element(), body: element(), addEventListener() {}, removeEventListener() {} }
globalThis.addEventListener = globalThis.removeEventListener = () => {}
globalThis.requestAnimationFrame = (work) => setTimeout(work, 1)
/** Pictures that arrive when a test says so. */
export const pictures = []
globalThis.Image = function () { return element('img') }
Object.defineProperty(FakeElement.prototype, 'src', { set(url) { this.url = url; if (url) pictures.push(this) }, get() { return this.url } })

export class FakePlane {
  constructor() { this.state = 'NONE'; this.calls = []; this.at = 0; this.tracks = [] }
  need(...states) { if (!states.includes(this.state)) { const e = new Error('InvalidStateError'); e.name = 'InvalidStateError'; throw e } }
  open(url) { this.need('NONE', 'IDLE'); this.url = url; this.state = 'IDLE'; this.calls.push('open') }
  close() { this.state = 'NONE'; this.calls.push('close') }
  stop() { this.need('READY', 'PLAYING', 'PAUSED', 'IDLE'); this.state = 'IDLE' }
  setListener(on) { this.on = on }
  setDisplayRect() { this.need('IDLE', 'READY', 'PLAYING', 'PAUSED') }
  setDisplayMethod() { this.need('IDLE', 'READY', 'PLAYING', 'PAUSED') }
  setStreamingProperty(name) { this.need('IDLE'); this.calls.push(name) }
  setBufferingParam() { this.need('IDLE') }
  setTimeoutForBuffering() { this.need('IDLE') }
  prepareAsync(done, failed) { this.need('IDLE'); const { url } = this; setTimeout(() => { if (this.url !== url || this.state !== 'IDLE') return; if (/broken/.test(url)) failed({ name: 'PLAYER_ERROR_NOT_SUPPORTED_FILE' }); else { this.state = 'READY'; done() } }, 5) }
  seekTo(ms, done) { this.need('READY', 'PLAYING', 'PAUSED'); if (this.isSeeking) throw new Error('busy'); this.isSeeking = true; this.calls.push(`seek ${ms}`); setTimeout(() => { this.isSeeking = false; this.at = ms; done() }, 5) }
  play() { this.need('READY', 'PAUSED'); this.state = 'PLAYING'; this.calls.push('play') }
  pause() { this.need('PLAYING'); this.state = 'PAUSED'; this.calls.push('pause') }
  getCurrentTime() { this.need('READY', 'PLAYING', 'PAUSED'); return this.at }
  getDuration() { return 100000 }
  getTotalTrackInfo() { this.need('READY', 'PLAYING', 'PAUSED'); return this.tracks }
  getCurrentStreamInfo() { this.need('READY', 'PLAYING', 'PAUSED'); return this.tracks.filter((x) => x.index === this.sound) }
  setSelectTrack(type, index) { this.need('PLAYING', 'PAUSED'); this.sound = index; this.calls.push(`${type} ${index}`) }
}
/** In small steps, so that everything else has had its turn too after a moment in which a busy computer didn't let the tests run. */
export const wait = async (ms) => { for (let left = ms; left > 0; left -= 5) await new Promise((resolve) => setTimeout(resolve, Math.min(left, 5))) }
