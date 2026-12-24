// The two things that can show a video: the TV's own player, which draws under the page, and a video element, for trying Bloom in a browser.
import { read, remove, write } from './store.js'

const avplay = () => window.webapis && window.webapis.avplay
export const isTV = () => !!avplay()
/** The TV's own scripts come after the first screen, so for a moment there's no player yet. */
export const isStarting = () => !!window.tizen && !avplay() && document.readyState !== 'complete'

const attempt = (work, otherwise) => { try { return work() } catch (e) { return otherwise } }
/** The version of the TV's system, such as 6.5, or 0 in a browser. */
export const system = () => attempt(() => parseFloat(window.tizen.systeminfo.getCapability('http://tizen.org/feature/platform.version')), 0)

/** What can be played as it is. The server changes only what's left. */
export function abilities() {
  if (!isTV()) return { containers: 'mp4,m4v,mov,mkv,webm', video: 'h264,hevc,vp9,av1', audio: 'aac,mp3,opus,flac', width: 3840, streamAudio: 'aac,mp3' }
  const version = system()
  return {
    containers: 'mkv,mp4,m4v,mov,ts,mpegts,m2ts,avi,webm,mpg,mpeg,vob,wmv,asf,flv,3gp',
    // Sets from 2020 on read AV1.
    video: `h264,hevc,vp8,vp9,mpeg2video,mpeg4,vc1,wmv3,msmpeg4v3${version >= 5.5 ? ',av1' : ''}`,
    // Samsung dropped DTS in 2018, and has never played TrueHD.
    audio: `aac,ac3,eac3,mp3,mp2,vorbis,pcm_s16le,pcm_s24le,wmav2,wmapro${version && version < 4 ? ',dts,dca' : ''}`,
    width: attempt(() => (window.webapis.productinfo.isUdPanelSupported() ? 3840 : 1920), 3840),
    streamAudio: 'ac3,eac3,aac,mp3',
  }
}

/**
 * Both have: open(url, { start, is4K, headers }), play(), pause(), seek(seconds), close(), time, length, pickAudio(place, streams),
 * and call `on.ready`, `on.playing`, `on.waiting(isWaiting)`, `on.ended`, `on.failed(words)`.
 */
export class PlaneEngine {
  constructor(on) { this.on = on; this.state = 'closed'; this.last = 0 }
  open(url, { start = 0, is4K = false }) {
    const player = avplay()
    attempt(() => player.stop()); attempt(() => player.close())
    const mine = this.turn = {}, isMine = () => this.turn === mine
    this.state = 'opening'
    this.start = start
    this.last = start
    this.track = null
    try {
      player.open(url)
      player.setListener({
        onbufferingstart: () => { if (isMine()) this.on.waiting(true) },
        onbufferingprogress: () => {},
        onbufferingcomplete: () => { if (isMine()) this.on.waiting(false) },
        oncurrentplaytime: (ms) => { if (isMine() && !this.isSeeking) { this.last = ms / 1000; this.useTrack() } },
        onstreamcompleted: () => { if (isMine()) { attempt(() => player.stop()); this.state = 'ended'; this.on.ended() } },
        onevent: () => {},
        onerror: (type) => { if (isMine()) this.fail(type) },
        onerrormsg: (type, words) => { if (isMine()) this.reason = words },
        ondrmevent: () => {},
        onsubtitlechange: () => {},
      })
      player.setDisplayRect(0, 0, 1920, 1080)
      attempt(() => player.setDisplayMethod('PLAYER_DISPLAY_MODE_LETTER_BOX'))
      if (is4K) attempt(() => player.setStreamingProperty('SET_MODE_4K', 'TRUE'))
      attempt(() => player.setTimeoutForBuffering(15))
      attempt(() => player.setBufferingParam('PLAYER_BUFFER_FOR_PLAY', 'PLAYER_BUFFER_SIZE_IN_SECOND', 2))
      attempt(() => player.setBufferingParam('PLAYER_BUFFER_FOR_RESUME', 'PLAYER_BUFFER_SIZE_IN_SECOND', 4))
      player.prepareAsync(() => {
        if (!isMine()) return
        const go = () => { if (!isMine()) return; this.isSeeking = false; this.state = 'ready'; this.on.ready(); if (this.wantsPlay) this.play() }
        if (start > 0) { this.isSeeking = true; try { player.seekTo(Math.round(start * 1000), go, go) } catch (e) { go() } } else go()
      }, (error) => { if (isMine()) this.fail(error && (error.name || error.message)) })
    } catch (e) { setTimeout(() => { if (isMine()) this.fail(e.name || e.message) }, 0) }
  }
  fail(type) { this.state = 'failed'; this.on.failed(this.reason || String(type || '')) }
  play() {
    this.wantsPlay = true
    if (!['ready', 'paused', 'playing'].includes(this.state)) return
    try { avplay().play(); this.state = 'playing'; this.on.playing() } catch (e) { this.fail(e.name) }
  }
  pause() { this.wantsPlay = false; if (this.state === 'playing') { attempt(() => avplay().pause()); this.state = 'paused' } }
  seek(to) {
    this.last = to
    if (!['ready', 'paused', 'playing'].includes(this.state)) return
    // Only the last of several quick seeks matters, and the player takes one at a time.
    if (this.isSeeking) { this.nextSeek = to; return }
    this.isSeeking = true
    const mine = this.turn, done = () => {
      if (this.turn !== mine) return
      this.isSeeking = false
      this.on.waiting(false)
      if (this.nextSeek != null) { const next = this.nextSeek; this.nextSeek = null; this.seek(next) }
    }
    this.on.waiting(true)
    try { avplay().seekTo(Math.round(to * 1000), done, done) } catch (e) { done() }
  }
  get time() { if (!this.isSeeking && ['playing', 'paused'].includes(this.state)) this.last = attempt(() => avplay().getCurrentTime() / 1000, this.last); return this.last }
  get length() { return attempt(() => avplay().getDuration() / 1000, 0) }
  /** Goes to one of the file's audio tracks. The TV leaves out those it can't read, so they're matched by language when the numbers differ. */
  pickAudio(place, streams) {
    const tracks = attempt(() => avplay().getTotalTrackInfo(), []).filter((x) => x.type === 'AUDIO')
    if (tracks.length < 2) return streams.length < 2
    let track = tracks.length === streams.length ? tracks[place] : null
    if (!track) {
      const wanted = streams[place], about = (x) => attempt(() => JSON.parse(x.extra_info), {})
      const same = tracks.filter((x) => String(about(x).language || '').slice(0, 2).toLowerCase() === String(wanted.Language || '').slice(0, 2).toLowerCase())
      track = same.find((x) => String(about(x).channels || '') === String(wanted.Channels || '')) || same[0]
    }
    if (!track) return false
    const isOn = this.hasTrack(track.index)
    if (!isOn && read('changingSound') === VERSION) return false
    this.track = isOn ? null : track.index
    return true
  }
  hasTrack(index) { return attempt(() => avplay().getCurrentStreamInfo().some((x) => x.type === 'AUDIO' && x.index === index), false) }
  /**
   * The TV starts with a file's first sound, and changes it only once the file is playing.
   * Samsung's player can lock up here and take the app with it. The note left behind then has the server send the chosen sound from the next launch on.
   */
  useTrack() {
    const { track } = this
    if (track == null || this.state !== 'playing') return
    this.track = null
    write('changingSound', VERSION)
    try { avplay().setSelectTrack('AUDIO', track) } catch (e) { this.fail(e.name) }
    remove('changingSound')
  }
  close() { this.turn = null; this.wantsPlay = false; this.isSeeking = false; this.nextSeek = null; this.state = 'closed'; attempt(() => avplay().stop()); attempt(() => avplay().close()) }
  /** The TV is going to another app, and back. */
  sleep() { if (this.state !== 'closed') attempt(() => avplay().suspend()) }
  wake() { if (this.state !== 'closed') attempt(() => avplay().restore()) }
}

export class ElementEngine {
  constructor(on) { this.on = on; this.state = 'closed'; this.last = 0 }
  open(url, { start = 0 }) {
    this.close()
    const video = this.video = document.createElement('video')
    video.id = 'video'
    video.muted = !!window.TEST_MUTED
    video.preload = 'auto'
    this.last = start
    this.state = 'opening'
    const mine = (work) => () => { if (this.video === video) work() }
    video.onloadedmetadata = mine(() => { if (start > 0) video.currentTime = start })
    video.oncanplay = mine(() => { if (this.state === 'opening') { this.state = 'ready'; this.on.ready(); if (this.wantsPlay) this.play() } })
    video.onplaying = mine(() => { this.state = 'playing'; this.on.waiting(false); this.on.playing() })
    video.onwaiting = video.onseeking = mine(() => this.on.waiting(true))
    video.onseeked = mine(() => this.on.waiting(false))
    video.onended = mine(() => { this.state = 'ended'; this.on.ended() })
    video.onerror = mine(() => { this.state = 'failed'; this.on.failed(video.error ? video.error.message : '') })
    document.body.insertBefore(video, document.getElementById('pages'))
    video.src = url
  }
  play() { this.wantsPlay = true; if (this.video && this.state !== 'opening') { const p = this.video.play(); if (p) p.catch(() => {}) } }
  pause() { this.wantsPlay = false; if (this.video) this.video.pause(); if (this.state === 'playing') this.state = 'paused' }
  seek(to) { this.last = to; if (this.video) this.video.currentTime = to }
  get time() { if (this.video && this.video.readyState > 0 && !this.video.seeking) this.last = this.video.currentTime; return this.last }
  get length() { return this.video && isFinite(this.video.duration) ? this.video.duration : 0 }
  pickAudio(place, streams) { return streams.length < 2 || place === 0 }
  close() { this.wantsPlay = false; this.state = 'closed'; const { video } = this; this.video = null; if (video) { video.removeAttribute('src'); video.load(); video.remove() } }
  sleep() {}
  wake() {}
}
