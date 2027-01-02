import { wait } from './setup'
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { zlibSync } from 'fflate'
import { Order, fragment } from '../src/player/film/boxes'
import { about, pack } from '../src/player/film/flac'
import { element } from '../src/player/ebml'
import { Blocks, outline, readTrack, split } from '../src/player/film/matroska'
import { outline as outlineMp4 } from '../src/player/film/mp4'
import { Reader, type Said } from '../src/player/film/read'
import { arranged, fitted, numbered, placesOf, soundOf, toStereo, unravel } from '../src/player/film/sound'

type Part = number | string | Iterable<number>
const bytes = (...parts: Part[]) => Uint8Array.from(parts.flatMap((one) => (typeof one === 'number' ? [one] : typeof one === 'string' ? [...new TextEncoder().encode(one)] : [...one])))
const n = (value: number, length = 4) => Array.from({ length }, (_, i) => Math.floor(value / 256 ** (length - 1 - i)) % 256)
const hex = (text: string) => Uint8Array.from(text.match(/../g)!, (one) => parseInt(one, 16))
const float = (value: number) => { const view = new DataView(new ArrayBuffer(8)); view.setFloat64(0, value); return new Uint8Array(view.buffer) }

// A small Matroska film, made here

const el = (id: number, ...inside: Part[]) => { const data = bytes(...inside), name: number[] = []; for (let left = id; left; left = Math.floor(left / 256)) name.unshift(left % 256); return bytes(name, 0x08, n(data.length), data) }
const AVC = hex('0164001fffe1000467640028010004')
const block = (track: number, time: number, isKey: boolean, ...data: Part[]) => el(0xa3, 0x80 | track, n(time < 0 ? 65536 + time : time, 2), isKey ? 0x80 : 0, ...data)
interface Made { time: number; blocks: Uint8Array[]; /** It has no picture, so the index doesn't know it. */ isUnlisted?: boolean }
function matroska(clusters: Made[], sound = el(0xae, el(0xd7, 2), el(0x83, 2), el(0x86, 'A_AAC'), el(0x63a2, 0x11, 0x90), el(0xe1, el(0xb5, float(48000)), el(0x9f, 2)))) {
  const info = el(0x1549a966, el(0x2ad7b1, n(1000000, 3)), el(0x4489, float(clusters.length * 1000)))
  const tracks = el(0x1654ae6b, el(0xae, el(0xd7, 1), el(0x83, 1), el(0x86, 'V_MPEG4/ISO/AVC'), el(0x63a2, AVC), el(0xe0, el(0xb0, n(1920, 2)), el(0xba, n(1080, 2)))), sound)
  const parts = clusters.map(({ time, blocks }) => el(0x1f43b675, el(0xe7, n(time)), ...blocks))
  const seek = (at: number) => el(0x114d9b74, el(0x4dbb, el(0x53ab, 0x1c, 0x53, 0xbb, 0x6b), el(0x53ac, n(at))))
  let at = seek(0).length + info.length + tracks.length
  const index = el(0x1c53bb6b, ...parts.map((one, i) => { const cue = el(0xbb, el(0xb3, n(clusters[i].time)), el(0xb7, el(0xf7, 1), el(0xf1, n(at)))); at += one.length; return clusters[i].isUnlisted ? [] : cue }))
  return bytes(el(0x1a45dfa3, el(0x4282, 'matroska')), el(0x18538067, seek(at), info, tracks, ...parts, index))
}
/** Four seconds of it: a picture every quarter of a second, and sound beside it. */
const clusters = [0, 1, 2, 3].map((second) => ({ time: second * 1000, blocks: [0, 1, 2, 3].flatMap((i) => [block(1, i * 250, i === 0, 'picture', second * 4 + i), block(2, i * 250, true, 'sound', second * 4 + i)]) }))
function serve(file: Uint8Array, answers: (count: number) => boolean = () => true) {
  let count = 0
  globalThis.fetch = (async (_: string, { headers }: { headers: { Range: string } }) => {
    if (!answers(++count)) return new Response(null, { status: 503 })
    const [, from, to] = /bytes=(\d+)-(\d+)/.exec(headers.Range)!
    return new Response(file.slice(Number(from), Number(to) + 1), { status: 206, headers: { 'Content-Range': `bytes ${from}-${to}/${file.length}` } })
  }) as typeof fetch
}
const from = (file: Uint8Array) => async (at: number, length: number) => file.slice(at, at + length)

test('blocks are the same whatever pieces the file arrives in', () => {
  const file = bytes(...clusters.map(({ time, blocks }) => el(0x1f43b675, el(0xe7, n(time)), el(0xec, n(0, 40)), ...blocks)))
  const read = (size: number) => { const tape = new Blocks(new Map([[1, { isZipped: false, isEncrypted: false, prefix: null }]]), 0.001), all = []; for (let at = 0; at < file.length; at += size) all.push(...tape.push(file.slice(at, at + size))); return all }
  const whole = read(file.length)
  assert.deepEqual(whole.map((one) => one.time), Array.from({ length: 16 }, (_, i) => i / 4))
  assert.deepEqual(whole.map((one) => one.isKey), Array.from({ length: 16 }, (_, i) => i % 4 === 0))
  for (const size of [1, 7, 100]) assert.deepEqual(read(size), whole)
  assert.throws(() => new Blocks(new Map(), 0.001).push(new Uint8Array(64)), /damaged/)
})
test('what was left out of the blocks or packed comes back', () => {
  const read = (how: object, data: Part) => new Blocks(new Map([[1, { isZipped: false, isEncrypted: false, prefix: null, ...how }]]), 0.001).push(block(1, 0, true, data))[0].frames
  assert.deepEqual(read({ prefix: bytes('the ') }, 'rest'), [bytes('the rest')])
  assert.deepEqual(read({ isZipped: true }, zlibSync(bytes('packed'))), [bytes('packed')])
})
test('several frames in one block are told apart, however their lengths are written', () => {
  const parts = [bytes(n(1, 3)), bytes(n(2, 300)), bytes(n(3, 5))], words = (all: Uint8Array[]) => all.map((one) => one.length)
  assert.deepEqual(words(split(bytes(2, 3, 255, 45, ...parts), 1)), [3, 300, 5])
  assert.deepEqual(words(split(bytes(2, n(7, 3), n(8, 3), n(9, 3)), 2)), [3, 3, 3])
  // 297 more than the 3 before it, in two bytes.
  assert.deepEqual(words(split(bytes(2, 0x83, n(0x4000 + 297 + 8191, 2), ...parts), 3)), [3, 300, 5])
  assert.deepEqual(words(split(bytes(1, 2, 3), 0)), [3])
})
test('reading begins at the last picture that stands by itself', async () => {
  const file = matroska(clusters), found = (await outline(file.slice(0, 65536), from(file)))!
  assert.equal(found.duration, 4)
  assert.deepEqual(found.tracks.map(({ type, codec, channels }) => [type, codec, channels]), [[1, 'V_MPEG4/ISO/AVC', 1], [2, 'A_AAC', 2]])
  const { time, at, tape } = found.begin(2.6, found.tracks)
  assert.equal(time, 2)
  assert.equal(tape.push(file.slice(at))[0].time, 2)
  // A file without an index can't be gone through.
  assert.equal(await outline(matroska([]), from(matroska([]))), null)
})

/** Until nothing more comes out of it. */
async function quiet(said: Said[]) { for (let same = 0, before = -1; same < 4; await wait(8)) { same = said.length === before ? same + 1 : 0; before = said.length } }
async function run(file: Uint8Array, wanted: object = {}, takes = (_: string) => true) {
  serve(file)
  const said: Said[] = [], reader = new Reader({ url: '/film', sound: 1, start: 0, until: 99, most: 8, ...wanted }, { say: (one) => said.push(one), takes, decoder: () => { throw new Error('Nothing to decode') } })
  // It isn't done before everything that was asked for is there.
  reader.open()
  await quiet(said)
  return { said, reader, pieces: (lane: string, turn = 0) => said.flatMap((one) => (one.what === 'piece' && one.lane === lane && one.turn === turn ? [one] : [])) }
}
test('a film comes out in pieces that a browser takes', async () => {
  const { said, pieces } = await run(matroska(clusters))
  assert.deepEqual(said[0], { what: 'known', keys: Float64Array.of(0, 1, 2, 3), duration: 4, types: { video: 'video/mp4; codecs="avc1.64001f"', audio: 'audio/mp4; codecs="mp4a.40.2"' }, weight: matroska(clusters).length / 4 })
  for (const lane of ['video', 'audio']) {
    assert.equal(said.filter((one) => one.what === 'kind' && one.lane === lane).length, 1, 'it says once what the track is')
    const all = pieces(lane)
    assert.equal(all[0].from, 0)
    for (let i = 1; i < all.length; i++) assert.ok(Math.abs(all[i].from - all[i - 1].to) < 0.3, 'nothing is missing in between')
    assert.ok(all.at(-1)!.to >= 3.75)
  }
  assert.equal(said.at(-1)!.what, 'end')
})
test('it reads no further than it was asked to, and goes on from another place', async () => {
  const { said, reader, pieces } = await run(matroska(clusters), { until: 0 })
  assert.ok(!said.some((one) => one.what === 'end'))
  reader.seek(1, 3.2, 99)
  await quiet(said)
  assert.equal(pieces('video', 1)[0].from, 3)
  assert.ok(pieces('audio', 1)[0].from >= 2.95)
  assert.deepEqual(said.at(-1), { what: 'end', turn: 1 })
})
test('what a browser would not play says so, and a server that is gone is something else', async () => {
  const failure = (said: Said[]) => said.find((one) => one.what === 'failed') as Extract<Said, { what: 'failed' }>
  assert.match(failure((await run(matroska(clusters), {}, (type) => !type.startsWith('video'))).said).reason, /picture/)
  assert.match(failure((await run(matroska(clusters), {}, (type) => !type.startsWith('audio'))).said).reason, /sound/)
  assert.equal(failure((await run(bytes('RIFF', n(0, 60)))).said).isGone, false)
  // One answer that doesn't come is no reason to give up.
  const file = matroska(clusters), said: Said[] = []
  serve(file, (count) => count !== 2)
  await new Reader({ url: '/film', sound: 1, start: 0, until: 99, most: 8 }, { say: (one) => said.push(one), takes: () => true, decoder: () => { throw new Error() } }).open()
  assert.equal(said.at(-1)!.what, 'end')
})

test('pictures get a time to be decoded at that never goes back', () => {
  const order = new Order(), shown = [0, 3, 1, 2, 6, 4, 5, 9, 7, 8], all = [...shown.flatMap((at, i) => { order.push(bytes(at), at / 24, i === 0); return order.take() }), ...order.take(true)]
  assert.deepEqual(all.map((one) => one.data[0]), shown, 'in the order of the file')
  assert.deepEqual(all.map((one) => Math.round((one.at + one.shift) / 3750)), shown)
  for (let i = 1; i < all.length; i++) assert.equal(all[i].at, all[i - 1].at + all[i - 1].duration)
  const made = new DataView(fragment(7, all).buffer), size = made.getUint32(0)
  assert.equal(made.getUint32(size), all.length + 8, 'the data follows the list')
  assert.equal(size + made.getUint32(size), made.byteLength)
})
test('pictures with the same time do not push the ones after them back', () => {
  // A film that was cut has three with the same time in the middle.
  const order = new Order(), shown = [0, 1, 2, 2, 2, 3, 4, 5, 6, 7, 8], all = [...shown.flatMap((at, i) => { order.push(bytes(i), at / 24, i === 0); return order.take() }), ...order.take(true)]
  assert.deepEqual(all.map((one) => Math.round((one.at + one.shift) / 3750)), shown)
  for (let i = 1; i < all.length; i++) assert.equal(all[i].at, all[i - 1].at + all[i - 1].duration)
  assert.deepEqual([all.at(-1)!.at, all.at(-1)!.duration], [8 * 3750, 3750])
})
test('a film whose first picture comes late begins with its sound, and with that picture standing', async () => {
  const second = (time: number, seen: boolean) => ({ time: time * 1000, isUnlisted: !seen, blocks: [0, 1, 2, 3].flatMap((i) => [...(seen ? [block(1, i * 250, i === 0, 'picture')] : []), block(2, i * 250, true, 'sound')]) })
  const made = matroska([0, 1, 2, 3, 4].map((at) => second(at, at >= 2))), { pieces } = await run(made), [first] = pieces('video')
  assert.deepEqual([first.from, pieces('video').flatMap((one) => one.keys)], [0, [0, 3, 4]])
  assert.ok(pieces('video').at(-1)!.to >= 4.75)
  assert.equal(pieces('audio')[0].from, 0)
  assert.equal((await run(made, { start: 1 })).pieces('audio')[0].from, 1)
  assert.equal((await run(made, { start: 3.5 })).pieces('video')[0].from, 3)
  // An MP4 whose picture begins a second after its sound.
  const beside = await run(mp4({ edit: [box('edts', full('elst', n(2), n(1000), n(0xffffffff), n(65536), n(4000), n(0), n(65536)))] }))
  assert.deepEqual([beside.pieces('video')[0].from, beside.pieces('audio')[0].from], [0, 0])
})

// A small MP4 film, with the list of what's in it at the end

const box = (name: string, ...inside: Part[]) => { const data = bytes(...inside); return bytes(n(data.length + 8), name, data) }
const full = (name: string, ...inside: Part[]) => box(name, n(0), ...inside)
function mp4({ edit = [] as Part[], shifts = [] as Part[], heard = 8 } = {}) {
  const lead = box('ftyp', 'isom', n(0)), samples = Array.from({ length: 8 }, (_, i) => [bytes('picture', i), bytes('sound', i)]), places = samples.map(() => [0, 0])
  let at = lead.length + 8
  samples.forEach((pair, i) => pair.forEach((one, j) => { places[i][j] = at; at += one.length }))
  const track = (id: number, kind: string, scale: number, step: number, size: number, entry: Uint8Array, ...more: Part[]) => box('trak', ...(id === 1 ? edit : []), box('mdia', full('mdhd', n(0, 8), n(scale), n(step * 8)), full('hdlr', n(0), kind, n(0, 13)), box('minf', box('stbl', full('stsd', n(1), entry), full('stts', n(1), n(8), n(step)), full('stsc', n(1), n(1), n(1), n(1)), full('stsz', n(size), n(id === 1 ? 8 : heard)), full('stco', n(8), ...places.map((one) => n(one[id - 1]))), ...more))))
  const picture = box('avc1', n(0, 24), n(1920, 2), n(1080, 2), n(0, 50), box('avcC', AVC)), sound = box('mp4a', n(0, 16), n(2, 2), n(16, 2), n(0), n(48000, 2), n(0, 2), full('esds', 3, 25, n(0, 3), 4, 17, 0x40, n(0, 12), 5, 2, 0x11, 0x90))
  const moov = box('moov', full('mvhd', n(0, 8), n(1000), n(4000), n(0, 80)), track(1, 'vide', 1000, 500, 8, picture, full('stss', n(2), n(1), n(5)), ...shifts), track(2, 'soun', 48000, 24000, 6, sound))
  return bytes(lead, box('mdat', ...samples.flat()), moov)
}
test('an MP4 is read as well, with its list wherever that is', async () => {
  const file = mp4(), found = (await outlineMp4(file.slice(0, 64), from(file)))!
  assert.equal(found.duration, 4)
  assert.deepEqual(found.tracks.map(({ type, codec, width, channels }) => [type, codec, width, channels]), [[1, 'V_MPEG4/ISO/AVC', 1920, 1], [2, 'A_AAC', 0, 2]])
  const { time, at, tape } = found.begin(3.4, found.tracks), all = [...file.slice(at)].flatMap((one) => tape.push(Uint8Array.of(one)))
  assert.equal(time, 2)
  assert.deepEqual(all.map((one) => [one.track, one.time, one.isKey]), [4, 5, 6, 7].flatMap((i) => [[1, i / 2, i === 4], [2, i / 2, true]]))
  assert.deepEqual(all[0].frames[0], bytes('picture', 4))
  const { said } = await run(file)
  assert.deepEqual(said.map((one) => one.what).filter((one) => one !== 'piece' && one !== 'kind'), ['known', 'end'])
})
test('an MP4 that begins inside its track begins at nothing', async () => {
  const shifts = [full('ctts', n(1), n(8), n(500))], start = async (file: Uint8Array) => { const found = (await outlineMp4(file.slice(0, 64), from(file)))!, { at, tape } = found.begin(0, found.tracks); return tape.push(file.slice(at)).filter((one) => one.track === 1).slice(0, 2).map((one) => one.time) }
  assert.deepEqual(await start(mp4({ shifts })), [0.5, 1])
  assert.deepEqual(await start(mp4({ shifts, edit: [box('edts', full('elst', n(1), n(4000), n(500), n(65536)))] })), [0, 0.5])
  // Nothing for a quarter of a second, and then the film.
  assert.deepEqual(await start(mp4({ edit: [box('edts', full('elst', n(2), n(250), n(0xffffffff), n(65536), n(4000), n(0), n(65536)))] })), [0.25, 0.75])
})

test('an MP4 that begins between two pictures that stand by themselves never goes before nothing', async () => {
  // The seventh of its pictures is the first to be seen, and the fifth is the one to begin with.
  const file = mp4({ edit: [box('edts', full('elst', n(1), n(4000), n(3000), n(65536)))] }), found = (await outlineMp4(file.slice(0, 64), from(file)))!, { time, at, tape } = found.begin(0, found.tracks), pictures = tape.push(file.slice(at)).filter((one) => one.track === 1)
  assert.equal(time, 0)
  assert.deepEqual(pictures.map((one) => [one.frames[0].at(-1), one.isKey]), [[4, true], [5, false], [6, false], [7, false]])
  assert.ok(pictures.every((one, i) => (i ? one.time > pictures[i - 1].time : one.time >= 0)) && pictures[2].time < 0.001 && pictures[3].time === 0.5)
})
test('a picture that lies on its side is still turned, and one with its edges cut off keeps its shape', async () => {
  const turn = bytes(n(0), n(65536), n(0), n(0xffff0000), n(0), n(0), n(0x04380000), n(0), n(0x40000000)), head = (matrix: Uint8Array) => full('tkhd', n(0, 36), matrix, n(0, 8)), start = async (file: Uint8Array) => (await run(file)).said.flatMap((one) => (one.what === 'kind' && one.lane === 'video' ? [Buffer.from(one.data)] : []))[0]
  assert.ok((await start(mp4({ edit: [head(turn)] }))).includes(Buffer.from(turn)))
  assert.ok(!(await start(mp4({ edit: [head(bytes(n(65536), n(0, 12), n(65536), n(0, 12), n(0x40000000)))] }))).includes(Buffer.from(turn)))
  const shape = (...more: Uint8Array[]) => { const entry = el(0xae, el(0xe0, el(0xb0, n(1920, 2)), el(0xba, n(1080, 2)), ...more)); return readTrack(entry, element(entry, 0)!).shape }, edges = [el(0x54aa, n(140, 2)), el(0x54bb, n(140, 2))]
  assert.deepEqual(shape(...edges), [1920, 1080])
  assert.deepEqual(shape(...edges, el(0x54b0, n(1920, 2)), el(0x54ba, n(800, 2))), [1920, 1080])
  assert.deepEqual(shape(el(0x54b0, n(2560, 2)), el(0x54ba, n(1080, 2))), [2560, 1080])
})

// Sound

test('there is silence where a film has no sound, so that it never stands still', async () => {
  const second = (time: number, sound: boolean) => ({ time: time * 1000, blocks: [0, 1, 2, 3].flatMap((i) => [block(1, i * 250, i === 0, 'picture'), ...(sound ? [block(2, i * 250, true, 'sound')] : [])]) })
  // Opus packets of 20 milliseconds, one every quarter of a second, from the fourth second to the eighth.
  const opus = el(0xae, el(0xd7, 2), el(0x83, 2), el(0x86, 'A_OPUS'), el(0x63a2, 'OpusHead', 1, 2, n(0, 2), n(48000), n(0, 3)), el(0xe1, el(0xb5, float(48000)), el(0x9f, 2)))
  const file = matroska(Array.from({ length: 30 }, (_, i) => second(i, i >= 4 && i < 8)), opus), { said, reader } = await run(file, { until: 20 })
  const kinds = said.flatMap((one) => (one.what === 'kind' && one.lane === 'audio' ? [one.type.slice(19, -1)] : []))
  assert.deepEqual(kinds, ['mp4a.40.2', 'Opus', 'mp4a.40.2'])
  const all = said.flatMap((one) => (one.what === 'piece' && one.lane === 'audio' ? [one] : []))
  assert.equal(all[0].from, 0)
  assert.ok(all.at(-1)!.to > 19 && !said.some((one) => one.what === 'end'), `${all.at(-1)!.to}`)
  for (let i = 1; i < all.length; i++) assert.ok(all[i].from - all[i - 1].to < 0.3, `nothing at ${all[i - 1].to}`)
  reader.close()
  // An MP4 says itself where its sound ends.
  const short = await run(mp4({ heard: 3 }))
  assert.ok(short.pieces('audio').at(-1)!.to > 3.3)
})
test('decoded sound can get more channels or another rate on the way', async () => {
  const track = { number: 2, type: 2, codec: 'A_DTS', setup: null, frame: 0, width: 0, height: 0, shape: [0, 0] as [number, number], colour: null, rate: 96000, outputRate: 0, channels: 8, isZipped: false, isEncrypted: false, prefix: null }
  const given: { scale: number; from: number; to: number; kind: object }[] = [], shapes = [[48000, 6], [48000, 6], [96000, 8], [96000, 8], [96000, 8]]
  const sound = soundOf(track, { takes: () => true, most: 8, failed: (problem) => { throw problem }, done: (samples, kind) => { const last = samples.at(-1)!; given.push({ scale: kind.scale, kind, from: samples[0].at / kind.scale, to: (last.at + last.duration) / kind.scale }) },
    decoder: () => ({ init: async () => {}, reset() {}, close() {}, decode: async (packets) => packets.map(({ time }) => { const [sampleRate, channels] = shapes.shift()!, sampleCount = sampleRate / 50; return { pcmData: new Float32Array(sampleCount * channels).buffer, format: 'f32', channels, sampleRate, sampleCount, pts: time } }) }) })!
  for (let i = 0; i < 5; i++) sound.push([new Uint8Array(800)], i / 50)
  await sound.finish()
  assert.deepEqual([...new Set(given.map((one) => one.scale))], [48000, 96000])
  assert.equal(new Set(given.map((one) => one.kind)).size, 2)
  given.forEach((one, i) => assert.ok(Math.abs(one.from - (i ? given[i - 1].to : 0)) < 0.0001))
  assert.ok(Math.abs(given.at(-1)!.to - 0.1) < 0.0001)
})

/** Reads what was packed, as far as this packs it. */
function unpackFlac(frame: Uint8Array, channels: number) {
  let at = 0
  const take = (count: number) => { assert.ok(at + count <= frame.length * 8, 'it goes on after its end'); let value = 0; for (; count > 0; count--, at++) value = value * 2 + (frame[at >> 3] >> 7 - (at & 7) & 1); return value }, signed = (count: number) => { const value = take(count); return value >= 2 ** (count - 1) ? value - 2 ** count : value }
  assert.equal(take(16), 0xfff9)
  take(16)
  for (let first = take(8); first > 0xbf; first = first << 1 & 0xff) take(8)
  const count = take(16) + 1
  take(8)
  return Array.from({ length: channels }, () => {
    const kind = take(8) >> 1, all: number[] = []
    if (kind === 0) { const same = signed(16); return new Array(count).fill(same) }
    if (kind === 1) { while (all.length < count) all.push(signed(16)); return all }
    const order = kind - 8
    while (all.length < order) all.push(signed(16))
    take(2)
    const parts = 1 << take(4)
    for (let part = 0; part < parts; part++) { const low = take(4); while (all.length < (part + 1) * count / parts) { let high = 0; while (!take(1)) high++; const value = high * 2 ** low + take(low), rest = value & 1 ? -(value + 1) / 2 : value / 2, [a = 0, b = 0, c = 0, d = 0] = all.slice(-4).reverse(); all.push(rest + [0, a, 2 * a - b, 3 * a - 3 * b + c, 4 * a - 6 * b + 4 * c - d][order]) } }
    return all
  })
}
test('packed sound is the same after unpacking', () => {
  const count = 1536, tone = Int16Array.from({ length: count }, (_, i) => Math.round(9000 * Math.sin(i / 20))), noise = Int16Array.from({ length: count }, (_, i) => (i * 40503 * (i + 7)) % 65536 - 32768), still = new Int16Array(count).fill(-3)
  for (const place of [0, 100, 300_000]) assert.deepEqual(unpackFlac(pack([tone, noise, still], place, 48000), 3), [tone, noise, still].map((one) => [...one]))
  assert.deepEqual(unpackFlac(pack([tone.subarray(0, 37)], 0, 44100), 1), [[...tone.subarray(0, 37)]])
})
test('Safari is not told that there may be very short frames', () => {
  const bytes = about(48000, 6)
  assert.deepEqual([...bytes.subarray(0, 4)], [16, 0, 16, 0])
  assert.equal((bytes[12] >> 1 & 7) + 1, 6)
})
test('speakers that are spelled out get their number', () => {
  const spelled = hex('118004c809000108c8000000'), code = (all: Uint8Array) => [...all].map((one) => one.toString(16).padStart(2, '0')).join('')
  assert.equal(code(numbered(spelled, 7)), '11b8')
  assert.equal(code(numbered(spelled, 12)), '11e0')
  // Those that have a number keep it, but Apple knows eight by another.
  assert.equal(code(numbered(hex('11b0'), 12)), '11b0')
  assert.equal(code(numbered(hex('11e056e500'), 7)), '11b8')
  assert.equal(code(numbered(hex('133856e59d4800'), 7)), '133856e59d4800')
  assert.equal(code(numbered(hex('133856e59d4800'), 12)), '1360')
  // Four in front and nothing else is no arrangement that a browser knows.
  assert.equal(code(numbered(hex('118004d00000'), 7)), '118004d00000')
})
test('what a browser takes goes to it as it is, and the rest has to be decoded', () => {
  const track = (codec: string, more = {}) => ({ number: 2, type: 2, codec, setup: hex('1190'), frame: 0, width: 0, height: 0, shape: [0, 0] as [number, number], colour: null, rate: 48000, outputRate: 0, channels: 2, isZipped: false, isEncrypted: false, prefix: null, ...more })
  let asked = ''
  const sound = (codec: string, takes: (type: string) => boolean, more = {}) => soundOf(track(codec, more), { takes, most: 8, decoder: (name) => { asked = name; return { init: async () => {}, decode: async () => [], reset() {}, close() {} } }, done() {}, failed() {} })?.type
  assert.equal(sound('A_AAC', () => true), 'audio/mp4; codecs="mp4a.40.2"')
  assert.equal(sound('A_AAC', () => true, { outputRate: 96000 }), 'audio/mp4; codecs="mp4a.40.5"')
  assert.equal(sound('A_EAC3', () => true), 'audio/mp4; codecs="ec-3"')
  assert.equal(asked, '')
  assert.equal(sound('A_EAC3', (type) => !type.includes('ec-3')), 'audio/mp4; codecs="fLaC"')
  assert.equal(asked, 'ac3')
  assert.equal(sound('A_TRUEHD', () => true), 'audio/mp4; codecs="fLaC"')
  assert.equal(sound('A_VORBIS', () => true), undefined)
  assert.equal(sound('A_DTS', () => false), undefined)
})
test('sound of six channels is mixed into two without getting too loud', () => {
  const one = (value: number) => new Float32Array(4).fill(value), [left, right] = toStereo([one(1), one(0), one(0), one(0), one(0), one(0)])
  assert.ok(left[0] > 0.3 && left[0] <= 1 && right[0] === 0)
  // Every speaker is on its side, however many there are: l is left, r is right and m is both.
  for (const sides of ['lrm', 'lrmm', 'lrmlr', 'lrm-lr', 'lrm-mlr', 'lrm-lrlr']) {
    assert.ok(toStereo([...sides].map(() => one(1))).every((all) => Math.abs(all[0] - 1) < 0.0001))
    ;[...sides].forEach((side, i) => { const [l, r] = toStereo([...sides].map((_, j) => one(i === j ? 1 : 0))); assert.deepEqual([l[0] > 0, r[0] > 0], [/[lm]/.test(side), /[rm]/.test(side)], `${sides} ${i}`) })
  }
})
test('every speaker keeps its place when sound is packed', () => {
  const pack = (count: number, name?: string) => arranged(Array.from({ length: count }, (_, i) => Float32Array.of(i + 1)), placesOf(count, name)).map(([value]) => Math.round(value * 100) / 100)
  // Packed: left, right, middle, bass, then the back, and with seven or eight the sides after that. Four are left and right in front and at the back.
  assert.deepEqual(pack(4, 'quad(side)'), [1, 2, 3, 4])
  assert.deepEqual(pack(4, '4.0'), [1, 2, 3, 2.83, 2.83])
  assert.deepEqual(pack(4), [1, 2, 3, 2.83, 2.83])
  assert.deepEqual(pack(4, '3.1'), [1, 2, 3, 4, 0, 0])
  assert.deepEqual(pack(5, '4.1'), [1, 2, 3, 4, 3.54, 3.54])
  assert.deepEqual(pack(6, '6.0'), [1, 2, 3, 0, 4, 5, 6])
  assert.deepEqual(pack(7, '7.0'), [1, 2, 3, 0, 4, 5, 6, 7])
  for (const [count, name] of [[1, 'mono'], [2, 'stereo'], [3, '3.0'], [5, '5.0'], [6, '5.1(side)'], [7, '6.1'], [8, '7.1']] as const) assert.deepEqual(pack(count, name), Array.from({ length: count }, (_, i) => i + 1))
  // The name is for the whole of it, and it may begin with less.
  assert.deepEqual(pack(6, '7.1'), [1, 2, 3, 4, 5, 6])
  const [left, right] = toStereo([1, 0, 0, 1].map((value) => Float32Array.of(value)), placesOf(4, 'quad'))
  assert.ok(left[0] > 0 && right[0] > 0)
})
test('sound never has more channels than someone wants', async () => {
  const fit = (count: number, name: string, most: number, ...loud: number[]) => fitted(Array.from({ length: count }, (_, i) => Float32Array.of(loud.includes(i) ? 1 : 0)), placesOf(count, name), most).map(([value]) => Math.round(value * 100) / 100)
  const layouts = [[1, 'mono'], [2, 'stereo'], [3, '2.1'], [3, '3.0'], [4, '3.1'], [4, '4.0'], [4, 'quad'], [5, '4.1'], [5, '5.0'], [6, '5.1'], [6, '6.0'], [7, '6.1'], [7, '7.0'], [8, '7.1'], [10, ''], [12, '7.1'], [16, '']] as const
  for (const [count, name] of layouts) for (const most of [2, 6, 8]) {
    const all = fit(count, name, most, ...Array(count).keys())
    assert.ok(all.length <= most && all.length >= Math.min(2, count) && all.every((one) => one <= 1), `${name} for ${most}: ${all}`)
  }
  // Left, right, middle and bass stay what they are, just as loud as each other. The back goes to the sides.
  for (const [count, name] of [[7, '6.1'], [8, '7.1']] as const) for (let i = 0; i < 4; i++) assert.deepEqual(fit(count, name, 6, i), Array.from({ length: 6 }, (_, j) => (i === j ? 0.59 : 0)))
  assert.deepEqual([fit(8, '7.1', 6, 4), fit(8, '7.1', 6, 6), fit(8, '7.1', 6, 5), fit(8, '7.1', 6, 7)], [[0, 0, 0, 0, 0.41, 0], [0, 0, 0, 0, 0.59, 0], [0, 0, 0, 0, 0, 0.41], [0, 0, 0, 0, 0, 0.59]])
  assert.deepEqual([fit(7, '6.1', 6, 4), fit(6, '6.0', 6, 3), fit(7, '7.0', 6, 3)], [[0, 0, 0, 0, 0.41, 0.41], [0, 0, 0, 0, 0.41, 0.41], [0, 0, 0, 0, 0.41, 0]])
  assert.deepEqual(fit(8, '7.1', 8, 4), [0, 0, 0, 0, 1, 0, 0, 0])
  // DTS:X has four more above, which the server doesn't count. They go to what's below them.
  for (const [above, below] of [[8, 0], [9, 1], [10, 4], [11, 5]]) for (const most of [6, 8]) assert.deepEqual(fit(12, '7.1', most, above).flatMap((one, i) => (one ? [i] : [])), [below])
  for (let i = 0; i < 8; i++) assert.deepEqual(fit(12, '7.1', 8, i), Array.from({ length: 8 }, (_, j) => (i === j ? 0.59 : 0)))
  assert.deepEqual([8, 9, 10, 11].map((i) => fit(12, '7.1', 2, i).map((one) => one > 0)), [[true, false], [false, true], [true, false], [false, true]])
  // Then it also stays one kind when the rest of the channels come later.
  const track = { number: 2, type: 2, codec: 'A_TRUEHD', setup: null, frame: 0, width: 0, height: 0, shape: [0, 0] as [number, number], colour: null, rate: 48000, outputRate: 0, channels: 8, isZipped: false, isEncrypted: false, prefix: null }
  for (const [most, kinds, whole] of [[8, 2, 8], [6, 1, 8], [2, 1, 8], [8, 2, 12], [6, 1, 12]]) {
    const given = new Set<object>(), counts = [6, 6, whole, whole]
    const sound = soundOf(track, { takes: () => true, most, layout: '7.1', failed: (problem) => { throw problem }, done: (_, kind) => given.add(kind),
      decoder: () => ({ init: async () => {}, reset() {}, close() {}, decode: async (packets) => packets.map(({ time }) => { const channels = counts.shift()!; return { pcmData: new Float32Array(960 * channels).buffer, format: 'f32', channels, sampleRate: 48000, sampleCount: 960, pts: time } }) }) })!
    for (let i = 0; i < 4; i++) sound.push([new Uint8Array(800)], i / 50)
    await sound.finish()
    assert.equal(given.size, kinds, `for ${most}`)
  }
})
test('decoded sound is read however it is laid out', () => {
  const made = (format: string, data: ArrayLike<number> & { buffer: ArrayBufferLike }) => unravel({ pcmData: data.buffer as ArrayBuffer, format, channels: 2, sampleRate: 48000, sampleCount: 2, pts: null }).map((all) => [...all])
  assert.deepEqual(made('s16', Int16Array.of(16384, -16384, 0, 8192)), [[0.5, 0], [-0.5, 0.25]])
  assert.deepEqual(made('f32', Float32Array.of(0.5, -0.5, 0, 0.25)), [[0.5, 0], [-0.5, 0.25]])
  assert.deepEqual(made('f32-planar', Float32Array.of(0.5, 0, -0.5, 0.25)), [[0.5, 0], [-0.5, 0.25]])
})

test('a guess supplies the first bytes of a jump, and two looks in the same key frame only fetch them once', async () => {
  for (const file of [matroska(clusters), mp4()]) {
    const { reader, said, pieces } = await run(file)
    let requests = 0
    serve(file, () => { requests++; return true })
    await Promise.all([reader.expect(2.1), reader.expect(2.5)])
    assert.equal(requests, 1)
    reader.seek(1, 2.2, 99)
    await quiet(said)
    assert.equal(requests, 1)
    assert.equal(pieces('video', 1)[0].from, 2)
    assert.deepEqual(said.at(-1), { what: 'end', turn: 1 })
    reader.close()
  }
})

test('an unavailable preview does not pause playback or affect the next jump', async () => {
  const file = matroska(clusters), { reader, said } = await run(file)
  serve(file, () => false)
  await reader.expect(2, 8)
  assert.deepEqual(said.at(-1), { what: 'still', request: 8, picture: null })
  serve(file)
  reader.seek(1, 2.5, 99)
  await quiet(said)
  assert.deepEqual(said.at(-1), { what: 'end', turn: 1 })
  reader.close()
})

test('audio can lead or follow the same pictures and keeps its timing after a jump', async () => {
  const { reader, pieces, said } = await run(matroska(clusters), { delay: -0.5 })
  const heard = (turn: number) => pieces('audio', turn).flatMap(({ from, data }) => {
    const packet = new Uint8Array(data).slice(-6)
    return new TextDecoder().decode(packet.slice(0, 5)) === 'sound' ? [[from, packet[5]]] : []
  })
  assert.deepEqual(heard(0)[0], [0, 2])
  assert.equal(pieces('video')[0].from, 0)
  assert.ok(pieces('audio').at(-1)!.to > 3.7)
  reader.seek(1, 2.1, 99, false, 0.5)
  await quiet(said)
  assert.deepEqual(heard(1).find(([at]) => at === 2), [2, 6])
  assert.ok(pieces('audio', 1).at(-1)!.to <= 4)
  reader.seek(2, 0, 99)
  await quiet(said)
  assert.deepEqual(heard(2)[0], [0.5, 0])
  assert.equal(pieces('audio', 2)[0].from, 0)
  reader.seek(3, 0, 99, false, 0)
  await quiet(said)
  assert.deepEqual(heard(3)[0], [0, 0])
  reader.close()
})

test('a short speculative response is discarded before a real jump', async () => {
  const file = matroska(clusters), { reader, said, pieces } = await run(file)
  globalThis.fetch = (async (_, init) => {
    const range = new Headers(init?.headers).get('Range')!.replace('=', ' ')
    return new Response(bytes('incomplete'), { status: 206, headers: { 'Content-Range': `${range}/${file.length}` } })
  }) as typeof fetch
  await reader.expect(2.1)
  let requests = 0
  serve(file, () => { requests++; return true })
  reader.seek(1, 2.2, 99)
  await quiet(said)
  assert.equal(requests, 1)
  assert.equal(pieces('video', 1)[0].from, 2)
  assert.deepEqual(said.at(-1), { what: 'end', turn: 1 })
  reader.close()
})
