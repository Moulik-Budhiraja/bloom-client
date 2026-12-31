// The Android app around these pages, on Sony's and other Android TVs. It plays videos with ExoPlayer under the page, which goes by the methods and events of a video element here.
export const shell = () => window.BloomTV || null
const ask = (run, none) => { try { const it = shell(); return it ? run(it) : none } catch (e) { return none } }

/** What the TV can decode, or pass on to a receiver: `{ video, audio, width }`. */
export const abilities = () => ask((it) => JSON.parse(it.abilities()), null)

let videos = 0, current = null

export class ShellVideo {
  constructor() { this.number = ++videos; this.serial = 0; this.readyState = 0; this.duration = NaN; this.paused = true; this.seeking = false; this.audioTracks = []; this.error = null }
  open(url, start) { current = this; this.aim = start; shell().open(this.number, url, Math.round(start * 1000)) }
  play() { this.paused = false; shell().play(this.number) }
  pause() { this.paused = true; shell().pause(this.number) }
  audioDelay(seconds) { shell().audioDelay(this.number, seconds) }
  speed(rate) { return ask((it) => { it.speed(this.number, rate); return true }, false) }
  picture(mode) { return ask((it) => { it.picture(this.number, mode); return true }, false) }
  get currentTime() { return this.seeking ? this.aim : shell().position(this.number) / 1000 }
  set currentTime(to) {
    this.aim = to
    this.seeking = true
    // What the player still says about the seek before is told apart by its number.
    shell().seek(this.number, ++this.serial, Math.round(to * 1000))
    if (this.onseeking) this.onseeking()
  }
  close() { if (current === this) current = null; this.isClosed = true; shell().close(this.number) }

  hear({ serial, name, duration, tracks, words }) {
    if (this.isClosed) return
    const call = (what) => { if (!this.isClosed && this[what]) this[what]() }
    if (duration > 0) this.duration = duration / 1000
    if (tracks) this.audioTracks = tracks.map((x, i) => this.track(x, i))
    if (name === 'error') { this.error = { message: words }; return call('onerror') }
    if (serial !== this.serial) return undefined
    if (name === 'ready') {
      const isFirst = !this.readyState
      this.readyState = 4
      if (isFirst) call('onloadedmetadata')
      // Something may have asked for another place by now.
      if (serial !== this.serial) return undefined
      if (this.seeking) { this.seeking = false; return call('onseeked') }
      return call('oncanplay')
    }
    if (name === 'waiting') { if (this.readyState) this.readyState = 2; return this.seeking ? undefined : call('onwaiting') }
    if (name === 'playing') return call('onplaying')
    if (name === 'ended') return call('onended')
    return undefined
  }
  track({ language, enabled }, i) {
    const video = this
    return { language, get enabled() { return enabled }, set enabled(is) { if (is && !enabled) shell().pickAudio(video.number, i); enabled = is } }
  }
}

let loudness = null
/** Named like Samsung's. */
export const speaker = () => shell() && {
  getVolume: () => shell().getVolume(), setVolume: (to) => shell().setVolume(to), setVolumeUp: () => shell().stepVolume(1), setVolumeDown: () => shell().stepVolume(-1),
  isMute: () => shell().isMute(), setMute: (is) => shell().setMute(is), setVolumeChangeListener: (run) => { loudness = run },
}

let request = 0, received
export const canOpenSubtitles = () => !!shell() && typeof shell().chooseSubtitle === 'function'
export function openSubtitles(done) {
  received = done
  shell().chooseSubtitle(++request)
}

window.bloomShell = (id, news) => {
  if (news.name === 'subtitle') {
    if (received && news.request === request) { const done = received; received = null; done(news.text) }
    return
  }
  if (news.name === 'volume') { if (loudness) loudness(); return }
  if (current && current.number === id) current.hear(news)
}
