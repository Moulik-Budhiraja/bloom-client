// The browser's own player, fed with a file or with the server's stream.
import type Hls from 'hls.js/light'
import type { Film } from './film'
import { abilities } from './profile'
import { Pulse } from './pulse'

declare const HLS_WORKER: string

export interface Opening { url: string; isStream: boolean; start: number; isPaused: boolean; isLive: boolean; /** The film's own file, for a browser that can't open it by itself. `url` is then what a television plays. */ film?: Film }

export class Engine {
  readonly video = document.createElement('video')
  readonly audio = document.createElement('audio')
  element: HTMLMediaElement = this.video
  /** Something is open, or being opened. */
  isOpen = false
  isWaiting = false
  hasPicture = false
  isEnded = false

  on = { ready: () => {}, playing: () => {}, paused: () => {}, moved: () => {}, waiting: () => {}, ended: () => {}, /** `isGone` when the server didn't answer, which says nothing about what it would send. */ failed: (_reason: string, _isGone = false) => {}, blocked: () => {}, small: (_isOn: boolean) => {} }

  private hls: Hls | null = null
  private film: Film | null = null
  private turn = 0
  private start = 0
  private repairs = 0
  /** Where it was when it began to wait. */
  private stoodAt = 0
  private pulse = new Pulse()

  constructor() {
    this.video.playsInline = true
    this.video.setAttribute('x-webkit-airplay', 'allow')
    // Chrome would otherwise draw a button of its own over the picture.
    this.video.disableRemotePlayback = false
    for (const element of [this.video, this.audio]) {
      element.preload = 'auto'
      const when = (name: string, run: () => void) => element.addEventListener(name, () => { if (this.element === element && this.isOpen) run() })
      when('loadedmetadata', () => { if (this.start > 0 && !this.hls && Math.abs(element.currentTime - this.start) > 1) element.currentTime = this.start })
      when('loadeddata', () => { this.hasPicture = true; this.on.ready() })
      when('playing', () => { this.wait(false); this.isEnded = false; this.on.playing() })
      when('pause', () => this.on.paused())
      when('play', () => this.on.playing())
      when('seeking', () => { this.isEnded = false; this.wait(true) })
      when('seeked', () => { this.wait(false); this.on.moved() })
      when('waiting', () => this.wait(true))
      // Safari says that it can go on, and may still stand there for a while.
      when('canplay', () => { if (element.paused) this.wait(false) })
      when('timeupdate', () => { if (!element.seeking && this.isWaiting && !element.paused && element.readyState > 2 && element.currentTime !== this.stoodAt) this.wait(false) })
      when('ended', () => { this.isEnded = true; this.on.ended() })
      when('error', () => { if (!this.hls) this.on.failed(element.error?.message || 'The file can\'t be read.', element.error?.code === MediaError.MEDIA_ERR_NETWORK) })
    }
    this.video.addEventListener('enterpictureinpicture', () => this.on.small(true))
    this.video.addEventListener('leavepictureinpicture', () => this.on.small(false))
    this.video.addEventListener('webkitpresentationmodechanged', () => this.on.small((this.video as any).webkitPresentationMode === 'picture-in-picture'))
  }

  /** Browsers only let a page make sound once someone has touched it, and forget the touch while the server is asked. This has to run in the touch itself. */
  unlock() { for (const element of [this.video, this.audio]) if (!element.src && !element.currentSrc) element.load() }

  private wait(isOn: boolean) { if (this.isWaiting === isOn) return; this.isWaiting = isOn; this.stoodAt = this.element.currentTime; this.on.waiting() }

  /** Whether the browser gets the file in pieces from here. */
  get isFilm() { return !!this.film }
  get currentFilm() { return this.film }
  /** Whether nothing comes of a film anymore that hasn't shown a picture yet. */
  get isSilent() { return !!this.film && !this.hasPicture && Date.now() - this.film.heardAt > 12_000 }
  /** Notices when it stands still without having said so. Answers whether it has been stuck for so long that it has to be opened again. */
  watch() {
    const state = this.pulse.look({ time: this.element.currentTime, loaded: this.loadedTo, isRunning: this.isOpen && !this.element.paused && !this.isEnded && !this.element.ended }, Date.now())
    if (state !== 'moves') this.wait(true)
    return state === 'stuck'
  }

  async open({ url, isStream, start, isPaused, isLive, film }: Opening, isAudio: boolean) {
    const turn = ++this.turn
    this.close(false)
    this.element = isAudio ? this.audio : this.video
    this.isOpen = true
    this.isEnded = false
    this.hasPicture = false
    this.start = start
    this.repairs = 0
    this.pulse.reset(Date.now())
    this.wait(true)
    if (film) {
      this.film = film
      film.on.failed = (reason, isGone) => { if (this.film === film) this.on.failed(reason, isGone) }
      film.attach(this.video, url)
    } else if (isStream && !abilities().playsHls) {
      const { default: Player } = await import('hls.js/light')
      if (turn !== this.turn) return
      if (!Player.isSupported()) return this.on.failed('This browser can\'t play streams.')
      const hls = this.hls = new Player({
        startPosition: isLive ? -1 : start, workerPath: HLS_WORKER, maxBufferLength: 40, maxMaxBufferLength: 120, maxBufferSize: 160_000_000, backBufferLength: 40,
        // The server makes a piece when it's asked for, which can take a while after moving far along.
        fragLoadPolicy: { default: { maxTimeToFirstByteMs: 60_000, maxLoadTimeMs: 120_000, timeoutRetry: { maxNumRetry: 2, retryDelayMs: 0, maxRetryDelayMs: 0 }, errorRetry: { maxNumRetry: 5, retryDelayMs: 1000, maxRetryDelayMs: 8000 } } },
        manifestLoadPolicy: { default: { maxTimeToFirstByteMs: 60_000, maxLoadTimeMs: 60_000, timeoutRetry: { maxNumRetry: 1, retryDelayMs: 0, maxRetryDelayMs: 0 }, errorRetry: { maxNumRetry: 1, retryDelayMs: 1000, maxRetryDelayMs: 8000 } } },
        playlistLoadPolicy: { default: { maxTimeToFirstByteMs: 60_000, maxLoadTimeMs: 60_000, timeoutRetry: { maxNumRetry: 2, retryDelayMs: 0, maxRetryDelayMs: 0 }, errorRetry: { maxNumRetry: 3, retryDelayMs: 1000, maxRetryDelayMs: 8000 } } },
      })
      hls.on(Player.Events.ERROR, (_, error) => {
        if (!error.fatal || turn !== this.turn) return
        if (error.type === Player.ErrorTypes.MEDIA_ERROR && this.repairs++ < 2) return hls.recoverMediaError()
        this.on.failed(error.reason || error.details, error.type === Player.ErrorTypes.NETWORK_ERROR && [0, 502, 503, 504].includes(error.response?.code ?? 0))
      })
      hls.loadSource(url)
      hls.attachMedia(this.element)
    } else {
      // The audio timing control uses Web Audio, which mutes cross-origin files loaded without CORS.
      if (!isAudio && !abilities().playsHls) this.video.crossOrigin = 'anonymous'
      // The browser starts to read at the right place when the address says where.
      this.element.src = start > 0 && !isStream ? `${url}#t=${start.toFixed(2)}` : url
      this.element.load()
    }
    if (!isPaused) this.play()
  }

  play() {
    if (this.isEnded) this.element.currentTime = 0
    this.element.play()?.catch((error: DOMException) => { if (error.name === 'NotAllowedError' && this.isOpen) this.on.blocked() })
  }
  pause() { this.element.pause() }
  seek(time: number) { this.isEnded = false; this.start = 0; this.element.currentTime = time }

  get time() { return this.start > 0 && this.element.readyState < 1 ? this.start : this.element.currentTime }
  /** Up to where there's something to see. Safari calls something that's still being made endless. */
  get length() { const { duration, seekable } = this.element; return Number.isFinite(duration) ? duration : seekable.length ? seekable.end(seekable.length - 1) : 0 }
  get isPaused() { return this.element.paused }
  /** How far what's loaded reaches from here. */
  get loadedTo() {
    const { buffered, currentTime } = this.element
    for (let i = 0; i < buffered.length; i++) if (buffered.start(i) <= currentTime + 0.5 && buffered.end(i) >= currentTime) return buffered.end(i)
    return 0
  }

  close(isOver = true) {
    if (isOver) this.turn++
    this.isOpen = false
    this.hls?.destroy()
    this.hls = null
    this.film?.close()
    this.film = null
    for (const element of [this.video, this.audio]) {
      if (!element.src && !element.currentSrc) continue
      element.pause()
      element.removeAttribute('src')
      element.load()
    }
    this.wait(false)
    this.hasPicture = false
  }
}
