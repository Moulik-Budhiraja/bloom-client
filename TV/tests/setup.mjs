// Just enough of a browser for the modules to load, and a stand-in for the TV's player that is as strict as the real one.
const kept = new Map()
globalThis.window = globalThis
globalThis.VERSION = 'test'
globalThis.localStorage = { getItem: (k) => (kept.has(k) ? kept.get(k) : null), setItem: (k, v) => kept.set(k, String(v)), removeItem: (k) => kept.delete(k) }
const element = () => ({ style: {}, classList: { add() {}, remove() {}, toggle() {} }, appendChild: (x) => x, insertBefore: (x) => x })
globalThis.document = { getElementById: element, createElement: element, createTextNode: () => ({}), documentElement: element(), body: element(), addEventListener() {} }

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
export const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms))
