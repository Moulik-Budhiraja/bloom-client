// Reads a film from a place on and hands it over piece by piece, as far ahead as it's asked to.
import { fragment, opening, Order, VIDEO_SCALE, videoKind, type Kind, type Sample } from './boxes'
import { isMatroska, LATE, outline as outlineMatroska, type Outline, type Track } from './matroska'
import { isMp4, outline as outlineMp4 } from './mp4'
import { still } from './still'
import { soundOf, type Decoder, type DecoderName, type Sound } from './sound'

export type Lane = 'video' | 'audio'
export interface Wanted { url: string; /** Which of the file's tracks to hear. */ sound: number | null; /** Shift sound relative to the picture, in seconds. */ delay?: number; start: number; until: number; most: number; /** Which speakers the sound is for, as the server calls it. */ layout?: string }
export type Said =
  | { what: 'still'; request: number; picture: ImageBitmap | null }
  | { what: 'known'; keys: Float64Array; duration: number; types: Partial<Record<Lane, string>>; /** Bytes in a second, on average. */ weight: number }
  | { what: 'piece'; lane: Lane; turn: number; data: ArrayBuffer; /** Where it begins and ends. */ from: number; to: number; /** When its pictures are that stand by themselves. */ keys?: number[] }
  /** What the pieces after it are. It's needed whatever part of the film they're from. */
  | { what: 'kind'; lane: Lane; type: string; data: ArrayBuffer }
  | { what: 'end'; turn: number }
  | { what: 'failed'; reason: string; /** The server didn't answer, which says nothing about the file. */ isGone: boolean }
interface Ways { say: (said: Said, given?: Transferable[]) => void; takes: (type: string) => boolean; decoder: (name: DecoderName) => Decoder }

/** The server couldn't be reached. */
class Away extends Error {}
const START = 131_072, STEP = 8_000_000, FIRST = 1_500_000
const pause = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms))

export class Reader {
  private outline!: Outline
  private video!: Track
  private sound: Sound | null = null
  private soundTrack: Track | null = null
  private order = new Order()
  private turn = 0
  private until = 0
  private reached = 0
  /** Up to where the file's sound was read, or silence put in its place. */
  private heard = 0
  private size = Infinity
  /** The start of a likely jump, kept separate from the uninterrupted read. */
  private guess?: { at: number; stop: AbortController; arriving: Promise<Uint8Array | null>; bytes?: Uint8Array }
  private count = 0
  private shape!: Kind
  private opened = new Map<Lane, Kind>()
  private stop = new AbortController()
  private wake = () => {}
  private isOver = false

  constructor(private readonly wanted: Wanted, private readonly ways: Ways) { this.until = wanted.until }

  async open() {
    try {
      const start = await this.fetch(0, START), read = isMp4(start) ? outlineMp4 : isMatroska(start) ? outlineMatroska : null, found = await read?.(start, (from, length) => this.fetch(from, length))
      if (this.isOver) return
      const video = found?.tracks.find((one) => one.type === 1), kind = video && !video.isEncrypted ? videoKind(video) : null
      if (!found || !video || !kind || !this.ways.takes(kind.type)) throw new Error("The browser can't play this picture")
      this.outline = found
      this.video = video
      this.shape = kind
      const track = this.wanted.sound == null ? null : found.tracks[this.wanted.sound]
      if (track) {
        const failed = (problem: Error) => this.fail(problem)
        this.sound = track.type === 2 && !track.isEncrypted ? soundOf(track, { takes: this.ways.takes, most: this.wanted.most, layout: this.wanted.layout, decoder: this.ways.decoder, done: (samples, kind) => this.give('audio', samples, kind), failed }) : null
        if (!this.sound) throw new Error("The browser can't play this sound")
        this.soundTrack = track
      }
      const keys = Float64Array.from(found.keys, (key) => key.time)
      this.ways.say({ what: 'known', keys, duration: found.duration, types: { video: kind.type, ...(this.sound ? { audio: this.sound.type } : {}) }, weight: Number.isFinite(this.size) && found.duration ? this.size / found.duration : 1e6 }, [keys.buffer])
      await this.run(this.wanted.start)
    } catch (problem) { this.fail(problem as Error) }
  }

  /** How far to read. */
  reach(until: number) { this.until = until; this.wake() }
  seek(turn: number, time: number, until: number, isNew = false, delay = this.wanted.delay) {
    this.wanted.delay = delay
    this.turn = turn
    this.until = until
    if (isNew) this.opened.clear()
    // It begins there once it knows the file.
    if (!this.outline) { this.wanted.start = time; return }
    this.stop.abort()
    this.stop = new AbortController()
    this.wake()
    this.run(time).catch((problem) => this.fail(problem))
  }
  close() { this.guess?.stop.abort(); this.guess = undefined; this.isOver = true; this.turn = -1; this.stop.abort(); this.sound?.close(); this.wake() }

  /** One low-priority read at most. A missed guess or an unsupported picture never interrupts playback. */
  async expect(time: number, request?: number) {
    let picture: ImageBitmap | null = null
    try {
      if (!this.outline || this.isOver) return
      const begin = this.outline.begin(time, this.soundTrack ? [this.video, this.soundTrack] : [this.video]), at = begin.at
      if (at >= this.size || !Number.isSafeInteger(at) || at < 0) return
      if (this.guess?.at !== at) {
        this.guess?.stop.abort()
        const stop = new AbortController(), end = Math.min(at + FIRST, this.size)
        const timer = setTimeout(() => stop.abort(), 5000)
        const arriving = fetch(this.wanted.url, { headers: { Range: `bytes=${at}-${end - 1}` }, signal: stop.signal, priority: 'low', cache: 'no-store' }).then(async (answer) => {
          const range = /^bytes (\d+)-(\d+)\//.exec(answer.headers.get('Content-Range') ?? '')
          if (answer.status !== 206 || !answer.body || !range || Number(range[1]) !== at || Number(range[2]) !== end - 1) { stop.abort(); return null }
          const stream = answer.body.getReader(), bytes = new Uint8Array(end - at)
          let length = 0
          for (;;) {
            const { done, value } = await stream.read()
            if (done) return length === bytes.length ? bytes : null
            if (length + value.length > bytes.length) { stop.abort(); return null }
            bytes.set(value, length)
            length += value.length
          }
        }).catch(() => null).finally(() => clearTimeout(timer))
        this.guess = { at, stop, arriving }
      }
      const guess = this.guess, bytes = await guess.arriving
      if (guess !== this.guess || !bytes) return
      guess.bytes = bytes
      if (request == null) return
      const key = begin.tape.push(bytes).find((block) => block.track === this.video.number && block.isKey)
      if (key?.frames[0]) picture = await still(this.video, key.frames[0])
    } catch { /* The chapter image, if any, will do. */ }
    finally {
      if (this.isOver) picture?.close()
      else if (request != null) this.ways.say({ what: 'still', request, picture }, picture ? [picture] : [])
    }
  }

  private fail(problem: Error) {
    if (this.isOver) return
    this.close()
    this.ways.say({ what: 'failed', reason: problem.message, isGone: problem instanceof Away })
  }

  private async run(time: number) {
    const { turn, outline, video, sound, soundTrack } = this, { signal } = this.stop
    // When sound is late, the part we need after a jump belongs to an earlier picture.
    const delay = sound ? this.wanted.delay ?? 0 : 0, begin = outline.begin(Math.max(0, time - Math.max(0, delay)), soundTrack ? [video, soundTrack] : [video])
    this.order = new Order()
    sound?.reset(begin.time)
    this.reached = this.heard = begin.time
    // Everything up to the picture that it begins with is for the one before.
    let hasBegun = false, samples: Sample[] = [], saidAt = 0, shown = begin.time
    const say = (isAll: boolean) => {
      samples.push(...this.order.take(isAll))
      const length = samples.length ? (samples[samples.length - 1].at - samples[0].at) / VIDEO_SCALE : 0
      if (!samples.length || (!isAll && saidAt && length < 0.5 && Date.now() - saidAt < 100)) return
      this.give('video', samples, this.shape)
      samples = []
      saidAt = Date.now()
    }
    for await (const piece of this.pieces(begin.at, signal)) {
      if (turn !== this.turn) return
      for (const block of begin.tape.push(piece)) {
        if (block.track === video.number) {
          if (!hasBegun && !block.isKey) continue
          // The first picture of a film that begins with sound alone stands from there on.
          const at = hasBegun || block.time < begin.time + LATE ? block.time : begin.time
          hasBegun = true
          shown = Math.max(shown, block.time)
          for (const one of block.frames) this.order.push(one, at, block.isKey)
        } else {
          const at = block.time + delay
          if (at < begin.time - 0.05 || (delay < 0 && at < 0) || (delay > 0 && outline.duration && at >= outline.duration)) continue
          sound!.push(block.frames, at)
          this.heard = Math.max(this.heard, at)
        }
      }
      // The sound can begin long after the picture, or end long before it. A Matroska file doesn't say so, but has what belongs together within a few seconds.
      const rest = soundTrack ? Math.min(shown, (begin.tape.coming?.(soundTrack.number) ?? shown - 3) + delay) : 0
      if (sound && rest > this.heard + 2) { sound.rest(rest); this.heard = rest }
      say(false)
      while (Math.min(this.reached, sound ? this.heard : Infinity) >= this.until && turn === this.turn) await new Promise<void>((resolve) => { this.wake = resolve })
      if (turn !== this.turn) return
    }
    if (turn !== this.turn) return
    say(true)
    // Safari shows nothing of an end that has no sound at all.
    if (sound && shown > this.heard + (delay < 0 ? 0 : 0.25)) sound.rest(shown)
    await sound?.finish()
    if (turn === this.turn) this.ways.say({ what: 'end', turn })
  }

  private give(lane: Lane, samples: Sample[], kind: Kind) {
    if (!samples.length || this.isOver) return
    const last = samples[samples.length - 1], from = samples[0].at / kind.scale, to = (last.at + last.duration) / kind.scale
    if (this.opened.get(lane) !== kind) {
      this.opened.set(lane, kind)
      const { height, width, shape, turned } = this.video, data = opening(kind, lane === 'video' ? { width: Math.round(height * shape[0] / shape[1]) || width, height, turned } : null)
      this.ways.say({ what: 'kind', lane, type: kind.type, data: data.buffer }, [data.buffer])
    }
    const data = fragment(++this.count, samples)
    if (lane === 'video') this.reached = to
    this.ways.say({ what: 'piece', lane, turn: this.turn, data: data.buffer, from, to, ...(lane === 'video' ? { keys: samples.filter((one) => one.isKey).map((one) => (one.at + one.shift) / kind.scale) } : {}) }, [data.buffer])
  }

  // MARK: The server

  /** Asks again for a while when the server doesn't answer. */
  private async ask(from: number, to: number, signal: AbortSignal): Promise<Response> {
    for (let tries = 0; ; tries++) {
      const answer = await fetch(this.wanted.url, { headers: { Range: `bytes=${from}-${to}` }, signal, cache: 'no-store' }).catch(() => null)
      if (signal.aborted) throw new Error('Stopped')
      if (answer?.status === 206) { this.size = Number(/\/(\d+)$/.exec(answer.headers.get('Content-Range') ?? '')?.[1] ?? Infinity); return answer }
      answer?.body?.cancel().catch(() => {})
      if (answer && answer.status < 500 && answer.status !== 429) throw new Error(`The server answered ${answer.status}`)
      if (tries > 5) throw new Away("The server didn't answer")
      await pause(Math.min(8000, 400 * 2 ** tries))
      if (signal.aborted) throw new Error('Stopped')
    }
  }
  private async fetch(from: number, length: number): Promise<Uint8Array> {
    const { signal } = this.stop, last = Math.min(this.size, from + length) - 1
    for (let tries = 0; ; tries++) {
      const all = await (await this.ask(from, last, signal)).arrayBuffer().catch(() => null)
      if (all) return new Uint8Array(all)
      if (signal.aborted || tries > 3) throw new Away("The server didn't answer")
    }
  }
  /** The rest of the file from a place on. It's asked for in parts, so that nothing has to be thrown away while a film is paused. */
  private async *pieces(at: number, signal: AbortSignal): AsyncGenerator<Uint8Array> {
    let step = FIRST, breaks = 0
    const found = this.guess
    // Don't wait for a slow guess. A real seek has priority.
    this.guess = undefined
    found?.stop.abort()
    if (found?.at === at && found.bytes) {
      yield found.bytes
      at += found.bytes.length
      step = STEP
    }
    while (at < this.size) {
      const answer = await this.ask(at, Math.min(this.size, at + step) - 1, signal).catch((problem) => { if (signal.aborted) return null; throw problem }), body = answer?.body?.getReader()
      if (!body) return
      step = STEP
      try {
        for (;;) {
          const { done, value } = await body.read()
          if (done) break
          at += value.length
          breaks = 0
          yield value
        }
      } catch {
        // A line that breaks is taken up again where it did.
        if (signal.aborted) return
        if (++breaks > 6) throw new Away("The server didn't answer")
        await pause(300 * breaks)
      } finally { body.cancel().catch(() => {}) }
    }
  }
}
