// The two things that can show a video: Samsung's own player, which draws under the page, and a video element, which is LG's player too. On an Android TV the app around the page stands in for the element.
import { read, remove, write } from './store.js'
import { abilities as shellAbilities, shell, ShellVideo } from './shell.js'
import { language } from './text.js'
import { isLG, lgVersion, lgWidth } from './tv.js'

const avplay = () => window.webapis && window.webapis.avplay
const speeds = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4]
export const isTV = () => !!avplay()
/** The TV's own scripts come after the first screen, so for a moment there's no player yet. */
export const isStarting = () => !!window.tizen && !avplay() && document.readyState !== 'complete'

const attempt = (work, otherwise) => { try { return work() } catch (e) { return otherwise } }
/** The version of the TV's system, such as 6.5, or 0 in a browser. */
export const system = () => attempt(() => parseFloat(window.tizen.systeminfo.getCapability('http://tizen.org/feature/platform.version')), 0)

/** What can be played as it is. The server changes only what's left. */
export function abilities() {
  const android = shell() && shellAbilities()
  if (android) return Object.assign({ containers: 'mkv,mp4,m4v,mov,ts,mpegts,m2ts,avi,webm,flv,3gp' }, android)
  if (isLG()) return lgAbilities(lgVersion())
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

/** LG has never played TrueHD, and left out DTS from 2020 to 2022. Anything it turns out not to read after all is sent by the server. */
export const lgAbilities = (version) => ({
  containers: 'mkv,mp4,m4v,mov,ts,mpegts,m2ts,avi,webm,mpg,mpeg,vob,wmv,asf,3gp',
  video: `h264,hevc,vp8,vp9,mpeg2video,mpeg4,vc1${version >= 5 ? ',av1' : ''}`,
  audio: `aac,ac3,eac3,mp3,mp2,pcm_s16le,pcm_s24le${version >= 24 ? ',opus' : ''}${version < 5 || version >= 23 ? ',dts,dca' : ''}`,
  width: lgWidth(),
  streamAudio: 'ac3,eac3,aac,mp3',
})

function wait(engine, waiting) {
  if (engine.waiting === waiting) return
  engine.waiting = waiting
  engine.on.waiting(waiting)
}

/**
 * Both have: open(url, { start, is4K, headers }), play(), pause(), seek(seconds), isSeeking, adjustRate(rate), close(), time, length, pickAudio(place, streams),
 * and call `on.ready`, `on.playing`, `on.waiting(isWaiting)`, `on.ended`, `on.failed(words)`.
 */
export class PlaneEngine {
  constructor(on) { this.on = on; this.state = 'closed'; this.last = 0 }
  open(url, { start = 0, is4K = false }) {
    const player = avplay()
    this.close()
    const mine = this.turn = {}, isMine = () => this.turn === mine
    this.state = 'opening'
    this.waiting = true
    this.start = start
    this.last = start
    this.duration = 0
    this.buffering = false
    this.reason = null
    this.track = null
    try {
      player.open(url)
      player.setListener({
        onbufferingstart: () => { if (isMine()) { this.buffering = true; wait(this, true) } },
        onbufferingprogress: () => {},
        onbufferingcomplete: () => { if (isMine()) { this.buffering = false; if (!this.isSeeking && this.state !== 'opening') wait(this, false) } },
        oncurrentplaytime: (ms) => { if (isMine() && !this.isSeeking) { this.last = ms / 1000; this.useTrack() } },
        onstreamcompleted: () => { if (isMine()) { this.turn = this.moving = null; attempt(() => player.stop()); this.state = 'ended'; this.on.ended() } },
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
        if (!isMine() || this.state !== 'opening' || this.moving) return
        if (this.start > 0) this.move(this.start); else this.prepared()
      }, (error) => { if (isMine()) this.fail(error && (error.name || error.message)) })
    } catch (e) { setTimeout(() => { if (isMine()) this.fail(e.name || e.message) }, 0) }
  }
  prepared() {
    const mine = this.turn
    this.state = 'ready'
    this.on.ready()
    if (this.turn === mine && !this.isSeeking && !this.buffering) wait(this, false)
    if (this.turn === mine && this.wantsPlay) this.play()
  }
  fail(type) { this.turn = this.moving = null; this.state = 'failed'; this.on.failed(this.reason || String(type || '')) }
  play() {
    this.wantsPlay = true
    if (this.isSeeking || !['ready', 'paused'].includes(this.state)) return
    try { avplay().play(); this.state = 'playing'; this.on.playing() } catch (e) { this.fail(e.name) }
  }
  pause() { this.wantsPlay = false; if (!this.isSeeking && this.state === 'playing') { attempt(() => avplay().pause()); this.state = 'paused' } }
  get isSeeking() { return !!this.moving || (this.state === 'opening' && this.start > 0) }
  seek(to) {
    this.last = to
    if (this.moving) { this.nextSeek = to; return }
    if (this.state === 'opening') { this.start = to; return }
    if (!['ready', 'paused', 'playing'].includes(this.state)) return
    this.move(to)
  }
  /** AVPlay takes one seek at a time. Wait for the last one before telling the group or starting playback. */
  move(to) {
    const mine = this.turn, moving = this.moving = {}
    const done = () => {
      if (this.moving !== moving) return
      this.moving = null
      if (this.nextSeek != null) {
        const next = this.nextSeek
        this.nextSeek = null
        if (next !== to) return this.move(next)
      }
      if (this.state === 'opening') return this.prepared()
      if (this.wantsPlay) this.play()
      else this.pause()
      if (this.turn === mine && !this.isSeeking && !this.buffering) wait(this, false)
    }
    wait(this, true)
    if (this.turn !== mine) return
    try { avplay().seekTo(Math.round(to * 1000), done, done) } catch (e) { done() }
  }
  get time() { if (!this.isSeeking && ['ready', 'playing', 'paused'].includes(this.state)) this.last = attempt(() => avplay().getCurrentTime() / 1000, this.last); return this.last }
  get length() { if (!this.isSeeking) this.duration = attempt(() => avplay().getDuration() / 1000, 0); return this.duration }
  // AVPlay's trick-play speeds cannot make a fractional correction.
  adjustRate() { return false }
  // Jellyfin's HLS playlists don't have the separate I-frame stream AVPlay needs.
  speeds(session) { return session.isDirect && typeof avplay().setSpeed === 'function' ? [1, 2, 4] : [] }
  speed(rate) { return attempt(() => { avplay().setSpeed(rate); return true }, false) }
  get pictures() { return ['Fit', 'Stretch'] }
  picture(mode) { return attempt(() => { avplay().setDisplayMethod(mode === 'Fit' ? 'PLAYER_DISPLAY_MODE_LETTER_BOX' : 'PLAYER_DISPLAY_MODE_FULL_SCREEN'); return true }, false) }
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
  close() { this.turn = this.moving = this.nextSeek = null; this.wantsPlay = false; this.state = 'closed'; attempt(() => avplay().stop()); attempt(() => avplay().close()) }
  /** The TV is going to another app, and back. */
  sleep() { if (this.state !== 'closed') attempt(() => avplay().suspend()) }
  wake() { if (this.state !== 'closed') attempt(() => avplay().restore()) }
}

export class ElementEngine {
  constructor(on) { this.on = on; this.state = 'closed'; this.last = 0 }
  open(url, { start = 0, offline = false }) {
    this.close()
    // A blob URL belongs to this page. An external player can't open it.
    this.native = !offline && !!shell()
    const video = this.video = this.native ? new ShellVideo() : document.createElement('video')
    video.id = 'video'
    video.muted = !!window.TEST_MUTED
    video.preload = 'auto'
    this.last = start
    // The Android player begins at the right place by itself.
    this.start = this.native ? 0 : start
    this.state = 'opening'
    this.waiting = true
    const mine = (work) => () => { if (this.video === video && this.state !== 'ended' && this.state !== 'failed') work() }
    video.onloadedmetadata = mine(() => {
      const to = this.start
      this.start = 0
      if (to > 0) video.currentTime = to
    })
    const ready = mine(() => {
      if (this.isSeeking || video.readyState < 3) return
      if (this.state === 'opening') { this.state = 'ready'; this.on.ready() }
      if (this.video !== video || this.isSeeking) return
      wait(this, false)
      if (this.video === video && this.wantsPlay) this.play()
    })
    video.oncanplay = video.onseeked = ready
    video.onplaying = mine(() => {
      if (!this.wantsPlay || video.paused || this.isSeeking) return
      wait(this, false)
      if (this.video === video && this.wantsPlay && this.state !== 'playing') { this.state = 'playing'; this.on.playing() }
    })
    video.onwaiting = video.onseeking = mine(() => wait(this, true))
    video.onended = mine(() => { this.state = 'ended'; this.on.ended() })
    video.onerror = mine(() => { this.state = 'failed'; this.on.failed(video.error ? video.error.message : '') })
    if (this.native) { video.open(url, start); return }
    document.body.insertBefore(video, document.getElementById('pages'))
    video.src = url
  }
  play() {
    this.wantsPlay = true
    if (!this.video || !this.video.paused || this.isSeeking || !['ready', 'paused'].includes(this.state)) return
    const p = this.video.play()
    if (p) p.catch(() => {})
  }
  pause() { this.wantsPlay = false; if (this.video) this.video.pause(); if (this.state === 'playing') this.state = 'paused' }
  get isSeeking() { return !!this.video && (this.start > 0 || !!this.video.seeking) }
  seek(to) {
    this.last = to
    if (!this.video) return
    if (this.state === 'opening' && !this.video.readyState) this.start = to
    else { this.start = 0; this.video.currentTime = to }
  }
  get time() { if (this.video && this.video.readyState > 0 && !this.isSeeking) this.last = this.video.currentTime; return this.last }
  get length() { return this.video && isFinite(this.video.duration) ? this.video.duration : 0 }
  adjustRate(rate) {
    // LG's and Android's leave the speed alone while a receiver gets the sound.
    if (!this.video || isLG() || !('playbackRate' in this.video)) return false
    return attempt(() => { this.video.playbackRate = rate; return Math.abs(this.video.playbackRate - rate) < 0.00001 }, false)
  }
  speeds() { return this.video && (this.native ? typeof shell().speed === 'function' : 'playbackRate' in this.video) ? speeds : [] }
  speed(rate) {
    if (!this.video) return false
    if (this.native) return this.video.speed(rate)
    return attempt(() => { this.video.playbackRate = rate; return Math.abs(this.video.playbackRate - rate) < 0.00001 }, false)
  }
  get canDelayAudio() { return this.native && typeof shell().audioDelay === 'function' }
  delayAudio(seconds) { this.video.audioDelay(seconds) }
  get pictures() { return ['Fit', 'Fill', 'Stretch'] }
  picture(mode) {
    if (!this.video) return false
    if (this.native) return this.video.picture(mode)
    this.video.style.objectFit = { Fit: 'contain', Fill: 'cover', Stretch: 'fill' }[mode]
    return true
  }
  /** Goes to one of the file's audio tracks, where they can be switched. The TV leaves out those it can't read, and then only a language that's there once is sure to be the right one. */
  pickAudio(place, streams) {
    if (streams.length < 2) return true
    const tracks = Array.from((this.video && this.video.audioTracks) || [])
    if (!tracks.length) return place === 0
    // Some languages have two codes, such as “ger” and “deu”.
    const spoken = (code) => language({ Language: code }), wanted = spoken(streams[place].Language)
    const same = tracks.filter((x) => spoken(x.language) === wanted)
    const track = tracks.length === streams.length ? tracks[place] : wanted && same.length === 1 && streams.filter((x) => spoken(x.Language) === wanted).length === 1 ? same[0] : null
    if (!track) return false
    if (!track.enabled) { tracks.forEach((x) => { if (x !== track) x.enabled = false }); track.enabled = true }
    return true
  }
  close() { this.wantsPlay = false; this.state = 'closed'; const { video } = this; this.video = null; if (video) { if (video.close) { video.close(); return } video.removeAttribute('src'); video.load(); video.remove() } }
  /** The TV is going to another app, and back. */
  sleep() { this.wasOn = this.wantsPlay; if (this.wantsPlay) this.pause() }
  wake() { if (this.wasOn) this.play(); this.wasOn = false }
}
