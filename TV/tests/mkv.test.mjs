import test from 'node:test'
import assert from 'node:assert/strict'
import { zlibSync } from 'fflate'
import { wait } from './setup.mjs'
const { app } = await import('../src/app.js')
const { Client } = await import('../src/api.js')
const { FileSubtitles } = await import('../src/mkv.js')
const { PGS } = await import('../src/pgs.js')

// A small Matroska file, made here

const bytes = (...parts) => Uint8Array.from(parts.flatMap((x) => (typeof x === 'number' ? [x] : typeof x === 'string' ? Array.from(new TextEncoder().encode(x)) : Array.from(x))))
const number = (n, length) => Array.from({ length }, (x, i) => Math.floor(n / 256 ** (length - 1 - i)) % 256)
const el = (id, ...inside) => { const data = bytes(...inside), name = []; for (let n = id; n; n = Math.floor(n / 256)) name.unshift(n % 256); return bytes(name, 0x08, number(data.length, 4), data) }
const track = (n, type, codec, ...more) => el(0xae, el(0xd7, n), el(0x83, type), el(0x86, codec), ...more)

function film(codec, blocks, encodings = []) {
  const info = el(0x1549a966, el(0x2ad7b1, number(1000000, 3)))
  const tracks = el(0x1654ae6b, track(1, 1, 'V_MPEGH/ISO/HEVC'), track(2, 2, 'A_AC3'), track(3, 17, codec, ...encodings))
  const groups = blocks.map((x) => el(0xa0, el(0xa1, 0x83, 0, 0, 0, x.data), el(0x9b, number(x.duration, 2)))), clock = el(0xe7, 0)
  const cluster = el(0x1f43b675, clock, ...groups)
  // The cues come after everything else, and the start of the file says where.
  const seek = (at) => el(0x114d9b74, el(0x4dbb, el(0x53ab, 0x1c, 0x53, 0xbb, 0x6b), el(0x53ac, number(at, 4))))
  const clusterAt = seek(0).length + info.length + tracks.length
  let relative = clock.length
  const cues = el(0x1c53bb6b, ...blocks.map((x, i) => { const cue = el(0xbb, el(0xb3, number(x.time, 4)), el(0xb7, el(0xf7, 3), el(0xf1, number(clusterAt, 4)), el(0xf0, number(relative, 4)))); relative += groups[i].length; return cue }))
  return bytes(el(0x1a45dfa3, el(0x4282, 'matroska')), el(0x18538067, seek(clusterAt + cluster.length), info, tracks, cluster, cues))
}
function serve(file) {
  const asked = []
  app.client = new Client({ base: 'http://server', token: 't', user: 'u', version: '10.8.10' })
  globalThis.fetch = async (url, { headers }) => {
    const [, from, to] = /bytes=(\d+)-(\d+)/.exec(headers.Range), part = file.slice(Number(from), Number(to) + 1)
    asked.push(part.length)
    return { status: 206, headers: { get: () => `bytes ${from}-${to}/${file.length}` }, arrayBuffer: async () => part.buffer.slice(part.byteOffset, part.byteOffset + part.length) }
  }
  return asked
}
const session = { item: { Id: 'a' }, source: { Id: 'a', Container: 'mkv', MediaStreams: [{ Index: 0, IsExternal: true }, { Index: 1 }, { Index: 2 }, { Index: 3 }] } }

async function read(file, time) {
  serve(file)
  const subtitles = new FileSubtitles(session, { Index: 3 })
  assert.equal(await subtitles.open(), true)
  subtitles.near(time)
  await wait(20)
  return subtitles
}

test('text comes from the file, near the moment being watched', async () => {
  const lines = (await read(film('S_TEXT/UTF8', [{ time: 1000, duration: 2000, data: 'Hello' }, { time: 5000, duration: 1500, data: '<i>Bye</i>' }, { time: 900000, duration: 1000, data: 'Much later' }]), 1)).lines
  assert.deepEqual(lines, [{ start: 1, end: 3, words: 'Hello' }, { start: 5, end: 6.5, words: '<i>Bye</i>' }])
})
test('styled and packed text is read too', async () => {
  const styled = await read(film('S_TEXT/ASS', [{ time: 1000, duration: 2000, data: '0,0,Default,,0,0,0,,{\\b1}One, two' }]), 1)
  assert.equal(styled.lines[0].words, 'One, two')
  const packed = el(0x6d80, el(0x6240, el(0x5034, el(0x4254, 0))))
  const zipped = await read(film('S_TEXT/UTF8', [{ time: 1000, duration: 2000, data: zlibSync(bytes('Packed')) }], [packed]), 1)
  assert.equal(zipped.lines[0].words, 'Packed')
})
test('a track with no place in the index is left to the server', async () => {
  serve(film('S_VOBSUB', [{ time: 1, duration: 1, data: 'x' }]))
  assert.equal(await new FileSubtitles(session, { Index: 3 }).open(), false)
  serve(film('S_TEXT/UTF8', []))
  assert.equal(await new FileSubtitles(session, { Index: 3 }).open(), false)
})

const segment = (type, ...data) => { const inside = bytes(...data); return bytes(type, number(inside.length, 2), inside) }
const shown = bytes(
  segment(0x16, number(1920, 2), number(1080, 2), 0x10, 0, 1, 0x80, 0, 0, 1, 0, 7, 0, 0, number(100, 2), number(900, 2)),
  segment(0x14, 0, 0, 1, 235, 128, 128, 255),
  // Two lines of four: one white pixel and three clear ones, then four white ones.
  segment(0x15, 0, 7, 0, 0xc0, 0, 0, 0, number(4, 2), number(2, 2), 1, 0, 3, 0, 0, 0, 0x84, 1, 0, 0),
  segment(0x80),
)
const gone = bytes(segment(0x16, number(1920, 2), number(1080, 2), 0x10, 0, 2, 0, 0, 0, 0), segment(0x80))

test('the pictures of a Blu-ray are drawn where they belong', () => {
  const pgs = new PGS(), picture = pgs.read(shown), alpha = Array.from(picture.parts[0].pixels).filter((x, i) => i % 4 === 3)
  assert.deepEqual([picture.width, picture.height, picture.parts[0].x, picture.parts[0].y], [1920, 1080, 100, 900])
  assert.deepEqual(alpha, [255, 0, 0, 0, 255, 255, 255, 255])
  assert.deepEqual(Array.from(picture.parts[0].pixels.slice(0, 3)), [255, 255, 255])
  assert.equal(pgs.read(gone), null)
})
test('a picture stays until the next one takes it away', async () => {
  const subtitles = await read(film('S_HDMV/PGS', [{ time: 1000, duration: 1, data: shown }, { time: 4000, duration: 1, data: gone }]), 1)
  assert.equal(subtitles.pictureAt(0.5), null)
  assert.equal(subtitles.pictureAt(2).parts.length, 1)
  assert.equal(subtitles.pictureAt(2), subtitles.pictureAt(3))
  assert.equal(subtitles.pictureAt(5), null)
})
