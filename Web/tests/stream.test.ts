import { Media, until, wait } from './setup'
import assert from 'node:assert/strict'
import { test } from 'node:test'
import type { Told } from '../src/player/film.worker'
import type { Lane, Said } from '../src/player/film/read'

/** A browser that keeps so many bytes of each kind, and throws away what was played when more comes. It only lets go of pictures up to one that stands by itself, and there's one every so many seconds. */
let room = Infinity, apart = 0.5, element: Media
class Kept extends EventTarget {
  updating = false
  parts: { from: number; to: number; size: number }[] = []
  constructor(public type: string) { super() }
  get size() { return this.parts.reduce((sum, one) => sum + one.size, 0) }
  get buffered() { return ranges(this.parts) }
  changeType(type: string) { this.type = type }
  appendBuffer(data: ArrayBuffer) {
    const [from, to, size] = new Float64Array(data)
    if (size) {
      while (this.size + size > room && this.parts.length && this.after(this.parts[0].to) < element.currentTime - 1) this.remove(0, this.parts[0].to)
      if (this.size + size > room) throw new DOMException('', 'QuotaExceededError')
      this.parts = [...this.parts.filter((one) => one.from !== from), { from, to, size }].sort((a, b) => a.from - b.from)
    }
    this.settle()
  }
  remove(from: number, to: number) { const end = this.after(to); this.parts = this.parts.filter((one) => one.from < from || one.to > end); this.settle() }
  /** The next place that something can begin at. */
  private after(time: number) { return this.type.startsWith('video') ? Math.ceil(time / apart) * apart : time }
  private settle() { this.updating = true; queueMicrotask(() => { this.updating = false; this.dispatchEvent(new Event('updateend')) }) }
}
function ranges(parts: { from: number; to: number }[]) {
  const all: [number, number][] = []
  for (const { from, to } of parts) { const last = all[all.length - 1]; if (last && from <= last[1] + 0.001) last[1] = to; else all.push([from, to]) }
  return { length: all.length, start: (i: number) => all[i][0], end: (i: number) => all[i][1] }
}
class Source extends EventTarget {
  static isTypeSupported(_type: string) { return true }
  readyState = 'closed'; duration = 0; lanes: Kept[] = []
  constructor() { super(); source = this; setTimeout(() => { this.readyState = 'open'; this.dispatchEvent(new Event('sourceopen')) }) }
  get sourceBuffers() { return this.lanes }
  addSourceBuffer(type: string) { const one = new Kept(type); this.lanes.push(one); return one }
  endOfStream() { this.readyState = 'ended' }
}
let source: Source
/** Hands over a film in pieces of half a second. `has` says how large each is, with nothing for one that isn't in the file. */
class Reading {
  onmessage!: (event: { data: Said }) => void
  told: Told[] = []
  private turn = 0; private at = 0; private until = 0
  constructor() { reading = this }
  postMessage(told: Told) {
    this.told.push(told)
    if ('open' in told) { this.until = told.open.until; this.at = told.open.start; setTimeout(() => { this.say({ what: 'known', keys: Float64Array.of(0, 9, 29, 61, 121), duration: 600, types: { video: 'video/mp4', audio: 'audio/mp4' }, weight: 2e6 }); for (const lane of ['video', 'audio'] as Lane[]) this.say({ what: 'kind', lane, type: `${lane}/mp4`, data: new Float64Array(3).buffer }); this.read() }) } else if ('seek' in told) { this.turn = told.turn; this.at = Math.floor(told.seek); this.until = told.until; setTimeout(() => this.read()) } else if ('reach' in told) { this.until = told.reach; setTimeout(() => this.read()) }
  }
  terminate() {}
  say(said: Said) { this.onmessage({ data: said }) }
  private read() {
    for (; this.at < this.until; this.at += 0.5) for (const lane of ['video', 'audio'] as Lane[]) { const size = has(lane, this.at); if (size) this.say({ what: 'piece', lane, turn: this.turn, data: Float64Array.of(this.at, this.at + 0.5, size).buffer, from: this.at, to: this.at + 0.5, keys: lane === 'video' && this.at % apart === 0 ? [this.at] : [] }) }
  }
  get seeks() { return this.told.filter((one) => 'seek' in one).length }
}
let reading: Reading, has = (_lane: Lane, _at: number) => 1
Object.assign(globalThis, { FILM_WORKER: 'film', Worker: Reading, MediaSource: Source })
URL.createObjectURL = () => 'blob:film'
const parts = () => { const { buffered } = element as unknown as { buffered: ReturnType<typeof ranges> }; return Array.from({ length: buffered.length }, (_, i) => ({ from: buffered.start(i), to: buffered.end(i) })) }
/** What's there around a moment. */
const around = (time: number) => parts().find(({ from, to }) => from <= time && to > time)

async function open(what: typeof has, most = Infinity) {
  const { Film } = await import('../src/player/film')
  has = what
  room = most
  element = new Media()
  Object.defineProperty(element, 'buffered', { get: () => { const [a, b] = source?.lanes ?? []; return a && b ? ranges(a.parts.filter((one) => b.parts.some((other) => other.from === one.from))) : ranges([]) } })
  const film = new Film({ url: '/film', sound: 1, start: 0, most: 6 })
  film.attach(element as unknown as HTMLVideoElement)
  element.readyState = 4
  await until(() => source?.lanes.length === 2 && parts().length)
  return film
}
/** Plays on by so many seconds, and says so wherever it has to stop. */
async function play(seconds: number) {
  for (let to = element.currentTime + seconds, stuck = 0; element.currentTime < to; await wait(0)) {
    const at = element.currentTime, part = around(at)
    if (part && part.to > at + 0.5) { element.currentTime = at + 0.5; element.tell('timeupdate'); stuck = 0; continue }
    if (part) element.currentTime = part.to - 0.1
    if (++stuck > 50) throw new Error(`It stands still at ${at}`)
    element.tell('waiting')
  }
}

test('a jump back into what the browser has thrown away reads it again, also while nothing plays', async () => {
  const film = await open((lane) => (lane === 'video' ? 1e6 : 1e4), 100e6)
  await play(80)
  assert.ok(!around(20))
  const before = reading.seeks
  // One that's still there needs nothing.
  element.currentTime = 75; element.tell('seeking'); await wait(10)
  assert.equal(reading.seeks, before)
  element.currentTime = 20; element.tell('seeking'); await until(() => around(20))
  assert.equal(reading.seeks, before + 1)
  film.close()
})
test('a film whose sound is missing for a while goes on after that, without reading the same part again and again', async () => {
  const film = await open((lane, at) => (lane === 'audio' && (at < 3 || (at >= 20 && at < 26)) ? 0 : 1e4))
  await play(8)
  assert.ok(element.currentTime > 10 && reading.seeks <= 1, `${reading.seeks} times`)
  await play(30)
  assert.ok(element.currentTime > 40 && reading.seeks <= 2, `${reading.seeks} times`)
  film.close()
})
test('one busy scene only makes it read less ahead for a while', async (t) => {
  const film = await open((lane, at) => (lane === 'video' ? (at >= 30 && at < 40 ? 8e6 : 1e6) : 1e4), 120e6), ahead = () => { const told = reading.told.flatMap((one) => ('reach' in one ? [one.reach] : 'seek' in one ? [one.until] : [])).at(-1)!; return told - element.currentTime }
  // Most of it fits, and it's tried once.
  assert.ok(ahead() > 31, `${ahead()}`)
  await play(45)
  assert.ok(ahead() > 9 && ahead() < 38, `${ahead()}`)
  const { now } = Date
  t.after(() => { Date.now = now })
  for (let i = 1; i < 12; i++) { Date.now = () => now() + i * 21_000; await play(3) }
  assert.ok(ahead() > 33, `${ahead()}`)
  film.close()
})
test("what's on the screen stays when there is no more room, however far apart the pictures are that stand by themselves", async (t) => {
  t.after(() => { apart = 0.5 })
  apart = 10
  const film = await open((lane) => (lane === 'video' ? 1e6 : 1e4), 31e6)
  while (element.currentTime < 60) { const before = element.currentTime; await play(0.5); assert.ok(element.currentTime - before < 0.8, `from ${before} to ${element.currentTime}`) }
  assert.equal(reading.seeks, 0)
  film.close()
})
test('a television gets a film from the server, and the page goes on with it afterwards', async () => {
  const film = await open(() => 1e4)
  await play(5)
  source.lanes = []
  source.readyState = 'closed'
  const before = reading.told.length
  for (const at of [100, 300]) { element.currentTime = at; element.tell('seeking'); element.tell('timeupdate') }
  await wait(5)
  assert.equal(reading.told.length, before)
  source.readyState = 'open'
  source.dispatchEvent(new Event('sourceopen'))
  await until(() => around(300))
  const told = reading.told.at(before)
  assert.ok(told && 'seek' in told && told.seek === 300 && told.isNew)
  // A film that was over and goes on opens again as well, and has everything still.
  source.readyState = 'open'
  const { seeks } = reading
  source.dispatchEvent(new Event('sourceopen'))
  await wait(5)
  assert.equal(reading.seeks, seeks)
  film.close()
})
test('sound can go on as another kind', async () => {
  const film = await open(() => 1e4)
  reading.say({ what: 'kind', lane: 'audio', type: 'audio/other', data: new Float64Array(3).buffer })
  await until(() => source.lanes[1].type === 'audio/other')
  assert.deepEqual(source.lanes.map((one) => one.type), ['video/mp4', 'audio/other'])
  film.close()
})

test('rapid audio timing changes refill once at the current picture', async (t) => {
  const film = await open(() => 1e4)
  t.after(() => film.close())
  element.currentTime = 3
  for (const delay of [0.05, 0.1, 0.15, -0.1]) film.setAudioDelay(delay)
  element.currentTime = 3.15
  await until(() => reading.seeks > 0)
  assert.deepEqual(reading.told.flatMap((one) => 'seek' in one ? [[one.seek, one.delay]] : []), [[3.15, -0.1]])
})

test('only a settled guess outside the buffer on an unconstrained connection reads ahead', async (t) => {
  const film = await open(() => 1e4)
  const line = { saveData: true, type: 'wifi', effectiveType: '4g' }
  Object.assign(navigator, { connection: line })
  t.after(() => { film.close(); Reflect.deleteProperty(navigator, 'connection') })
  const guesses = () => reading.told.flatMap((one) => 'expect' in one ? [one.expect] : [])
  film.expect(190); await wait(120)
  line.saveData = false
  line.type = 'cellular'
  film.expect(110); await wait(120)
  line.type = 'wifi'
  film.expect(5); await wait(120)
  film.expect(200); film.expect(null); await wait(120)
  assert.deepEqual(guesses(), [])
  film.expect(300); film.expect(320)
  await until(() => guesses().length)
  assert.deepEqual(guesses(), [320])
})
