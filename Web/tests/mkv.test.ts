import { wait } from './setup'
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { zlibSync } from 'fflate'
import { EmbeddedSubtitles, isMatroska } from '../src/player/mkv'

// A small Matroska file, made here

type Part = number | string | Iterable<number>
const bytes = (...parts: Part[]) => Uint8Array.from(parts.flatMap((one) => (typeof one === 'number' ? [one] : typeof one === 'string' ? [...new TextEncoder().encode(one)] : [...one])))
const number = (n: number, length: number) => Array.from({ length }, (_, i) => Math.floor(n / 256 ** (length - 1 - i)) % 256)
const el = (id: number, ...inside: Part[]) => { const data = bytes(...inside), name: number[] = []; for (let n = id; n; n = Math.floor(n / 256)) name.unshift(n % 256); return bytes(name, 0x08, number(data.length, 4), data) }
const track = (n: number, type: number, codec: string, ...more: Part[]) => el(0xae, el(0xd7, n), el(0x83, type), el(0x86, codec), ...more)

interface Line { time: number; duration: number; data: string | Uint8Array }
function film(codec: string, blocks: Line[], encodings: Part[] = []) {
  const info = el(0x1549a966, el(0x2ad7b1, number(1000000, 3)))
  const tracks = el(0x1654ae6b, track(1, 1, 'V_MPEGH/ISO/HEVC'), track(2, 2, 'A_AC3'), track(3, 17, codec, ...encodings))
  const groups = blocks.map((one) => el(0xa0, el(0xa1, 0x83, 0, 0, 0, one.data), el(0x9b, number(one.duration, 2)))), clock = el(0xe7, 0)
  const cluster = el(0x1f43b675, clock, ...groups)
  // The index comes after everything else, and the start of the file says where.
  const seek = (at: number) => el(0x114d9b74, el(0x4dbb, el(0x53ab, 0x1c, 0x53, 0xbb, 0x6b), el(0x53ac, number(at, 4))))
  const clusterAt = seek(0).length + info.length + tracks.length
  let relative = clock.length
  const index = el(0x1c53bb6b, ...blocks.map((one, i) => { const cue = el(0xbb, el(0xb3, number(one.time, 4)), el(0xb7, el(0xf7, 3), el(0xf1, number(clusterAt, 4)), el(0xf0, number(relative, 4)))); relative += groups[i].length; return cue }))
  return bytes(el(0x1a45dfa3, el(0x4282, 'matroska')), el(0x18538067, seek(clusterAt + cluster.length), info, tracks, cluster, index))
}
/** Sends parts of a file. `fails` says which of the requests go wrong. */
function serve(file: Uint8Array, fails: (count: number) => boolean = () => false) {
  const asked: number[] = []
  globalThis.fetch = (async (_: string, { headers }: { headers: { Range: string } }) => {
    const [, from, to] = /bytes=(\d+)-(\d+)/.exec(headers.Range)!, part = file.slice(Number(from), Number(to) + 1)
    asked.push(part.length)
    return fails(asked.length) ? new Response(null, { status: 500 }) : new Response(part, { status: 206 })
  }) as typeof fetch
  return asked
}
async function read(file: Uint8Array, time: number, place = 2) {
  serve(file)
  const subtitles = new EmbeddedSubtitles('/film', place), kind = await subtitles.open()
  subtitles.near(time)
  await wait(30)
  return { kind, subtitles, words: () => subtitles.blocks().map((one) => new TextDecoder().decode(one.data)) }
}

test('text comes out of the file, near the moment being watched', async () => {
  const { kind, subtitles, words } = await read(film('S_TEXT/UTF8', [{ time: 1000, duration: 2000, data: 'Hello' }, { time: 5000, duration: 1500, data: 'Bye' }, { time: 900000, duration: 1000, data: 'Much later' }]), 1)
  assert.equal(kind, 'text')
  assert.deepEqual(words(), ['Hello', 'Bye'])
  assert.deepEqual(subtitles.blocks().map(({ time, duration }) => [time, duration]), [[1, 2], [5, 1.5]])
  subtitles.near(895)
  await wait(30)
  assert.deepEqual(words(), ['Hello', 'Bye', 'Much later'])
})
test('styled and packed text is read too', async () => {
  const styled = await read(film('S_TEXT/ASS', [{ time: 1000, duration: 2000, data: '0,0,Default,,0,0,0,,One, two' }]), 1)
  assert.equal(styled.kind, 'ass')
  const packing = (...inside: Part[]) => [el(0x6d80, el(0x6240, el(0x5034, ...inside)))]
  assert.deepEqual((await read(film('S_TEXT/UTF8', [{ time: 1000, duration: 2000, data: zlibSync(bytes('Packed')) }], packing(el(0x4254, 0))), 1)).words(), ['Packed'])
  // The first letters that all blocks share can be left out of them.
  assert.deepEqual((await read(film('S_TEXT/UTF8', [{ time: 1000, duration: 2000, data: 'rest' }], packing(el(0x4254, 3), el(0x4255, 'the '))), 1)).words(), ['the rest'])
})
test('what cannot be read here is left to the server', async () => {
  const kindOf = async (file: Uint8Array, place = 2) => { serve(file); return new EmbeddedSubtitles('/film', place).open() }
  assert.equal(await kindOf(film('S_VOBSUB', [{ time: 1, duration: 1, data: 'x' }])), null)
  assert.equal(await kindOf(film('S_TEXT/UTF8', [])), null)
  assert.equal(await kindOf(film('S_TEXT/UTF8', [{ time: 1, duration: 1, data: 'x' }]), 1), null)
  assert.equal(await kindOf(film('S_TEXT/UTF8', [{ time: 1, duration: 1, data: 'x' }]), 9), null)
  assert.equal(await kindOf(bytes('RIFF, which is another kind of file')), null)
  globalThis.fetch = (async () => new Response('all of it', { status: 200 })) as typeof fetch
  await assert.rejects(new EmbeddedSubtitles('/film', 2).open())
})
test('a line that failed to arrive is asked for again', async () => {
  const file = film('S_TEXT/UTF8', [{ time: 1000, duration: 2000, data: 'Hello' }])
  let isBroken = false
  serve(file, () => isBroken)
  const subtitles = new EmbeddedSubtitles('/film', 2)
  await subtitles.open()
  isBroken = true
  subtitles.near(1)
  await wait(30)
  assert.equal(subtitles.blocks().length, 0)
  isBroken = false
  await wait(1100)
  assert.equal(subtitles.blocks().length, 1)
})
test('only films on the server are read this way', () => {
  assert.equal(isMatroska({ Container: 'mkv,webm', Protocol: 'File' }), true)
  assert.equal(isMatroska({ Container: 'mp4', Protocol: 'File' }), false)
  assert.equal(isMatroska({ Container: 'mkv', Protocol: 'Http' }), false)
  assert.equal(isMatroska({ Container: 'mkv', Protocol: 'File', IsInfiniteStream: true }), false)
})
