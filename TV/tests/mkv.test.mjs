import test from 'node:test'
import assert from 'node:assert/strict'
import { zlibSync } from 'fflate'
import { FakePlane, wait } from './setup.mjs'
const { app, start, useAccount } = await import('../src/app.js')
const { Client } = await import('../src/api.js')
const { FileSubtitles } = await import('../src/mkv.js')
const { PGS } = await import('../src/pgs.js')
const player = await import('../src/player.js')
const { pick, picked } = await import('../src/session.js')
const { Subtitles } = await import('../src/subtitles.js')
const { Page } = await import('../src/ui.js')

// A film is always closed onto the page it was opened from.
start(new Page())

globalThis.ImageData = function () {}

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
  const cues = el(0x1c53bb6b, ...blocks.map((x, i) => { const cue = el(0xbb, el(0xb3, number(x.time, 4)), el(0xb7, el(0xf7, 3), el(0xf1, number(clusterAt, 4)), el(0xf0, number(relative, 4)), ...(x.isSaid ? [el(0xb2, number(x.duration, 2))] : []))); relative += groups[i].length; return cue }))
  return bytes(el(0x1a45dfa3, el(0x4282, 'matroska')), el(0x18538067, seek(clusterAt + cluster.length), info, tracks, cluster, cues))
}
/** `trouble` can answer a request in its place, or hold it up. */
function serve(file, trouble = () => null) {
  const asked = []
  // It's another film each time.
  session.file = session.part = null
  app.client = new Client({ base: 'http://server', token: 't', user: 'u', version: '10.8.10' })
  globalThis.fetch = async (url, { headers, signal }) => {
    const range = /bytes=(\d+)-(\d+)/.exec(headers.Range)
    asked.push(range ? Number(range[2]) + 1 - range[1] : url)
    const instead = await trouble(signal, range ? Number(range[1]) : -1)
    if (instead) return instead
    if (!range) return { ok: true, text: async () => JSON.stringify({ TrackEvents: [{ StartPositionTicks: 1e7, EndPositionTicks: 3e7, Text: 'From the server' }] }) }
    const [, from, to] = range, part = file.slice(Number(from), Number(to) + 1)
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

// When the line goes, and going back. The clock is moved by hand.

/** Lets everything go on that has its answer. */
const settle = () => new Promise((resolve) => setImmediate(resolve))
const byHand = (t) => t.mock.timers.enable({ apis: ['setTimeout', 'Date'], now: 1e12 })
/** Lets time pass as the player does, which looks five times a second. */
async function pass(t, seconds, look) { for (let i = 0; i < seconds * 5; i++) { look(i / 5); await settle(); t.mock.timers.tick(200); await settle() } }
/** What opening a file comes to, with time passing meanwhile. */
async function comes(t, opening) { let is; opening.then((x) => { is = x }); for (let i = 0; i < 1000 && is === undefined; i++) { await settle(); t.mock.timers.tick(10) } return is }
const TROUBLE = {
  'is refused': () => { throw new TypeError('Failed to fetch') },
  'breaks off': () => ({ status: 206, headers: { get: () => '' }, arrayBuffer: async () => { throw new TypeError('network error') } }),
  'gets an error': () => ({ status: 503, headers: { get: () => '' } }),
  'never has an answer': (signal) => new Promise((resolve, reject) => signal.addEventListener('abort', () => reject(new Error('Stopped')))),
}
const pages = (subtitles) => subtitles.cues.filter((x) => x.page).length
const everyTen = (minutes, data) => Array.from({ length: minutes * 6 }, (x, i) => ({ time: i * 10000 + 1000, duration: 4000, data: data(i) }))

// That's what the server says while the disk with the films is away.
const MISSING = () => ({ status: 404, headers: { get: () => null } }), WHOLE = () => ({ status: 200, headers: { get: () => null }, arrayBuffer: async () => new ArrayBuffer(0) })
for (const [name, trouble] of Object.entries(Object.assign({ 'is told there’s no such file': MISSING }, TROUBLE))) test(`when every request ${name} for half a minute, the lines come after it`, async (t) => {
  byHand(t)
  let isGone = false
  serve(film('S_TEXT/UTF8', everyTen(5, (i) => `Line ${i}`)), (signal) => (isGone ? trouble(signal) : null))
  const subtitles = new FileSubtitles(session, { Index: 3 })
  assert.equal(await subtitles.open(), true)
  isGone = true
  await pass(t, 30, (s) => subtitles.near(s))
  assert.deepEqual(subtitles.lines, [])
  isGone = false
  await pass(t, 15, (s) => subtitles.near(30 + s))
  assert.deepEqual(subtitles.lines.filter((x) => x.start > 32).slice(0, 8).map((x) => x.words), Array.from({ length: 8 }, (x, i) => `Line ${i + 4}`))
})
test('a request without an answer in time, or with the whole film for one, is stopped', async (t) => {
  byHand(t)
  // The TV has six connections to a server, so those that hang would keep everything else waiting.
  for (const [trouble, isAtOnce] of [[TROUBLE['never has an answer']], [() => ({ status: 206, headers: { get: () => '' }, arrayBuffer: () => new Promise(() => {}) })], [WHOLE, true], [MISSING, true]]) {
    const signals = []
    serve(bytes(), (signal) => { signals.push(signal); return trouble(signal) })
    new FileSubtitles(session, { Index: 3 }).open().catch(() => {})
    await pass(t, 9, () => {})
    assert.deepEqual(signals.map((x) => x.aborted), [!!isAtOnce])
    await pass(t, 6, () => {})
    assert.deepEqual(signals.map((x) => x.aborted), [true])
  }
})
test('a line that’s broken in the file isn’t asked for again and again', async (t) => {
  byHand(t)
  const packed = el(0x6d80, el(0x6240, el(0x5034, el(0x4254, 0)))), asked = serve(film('S_TEXT/UTF8', [{ time: 1000, duration: 2000, data: 'Not packed' }], [packed])), subtitles = new FileSubtitles(session, { Index: 3 })
  await subtitles.open()
  asked.length = 0
  await pass(t, 20, () => subtitles.near(1))
  assert.deepEqual(asked, [2048, 2048, 2048])
})
for (const minutes of [6, 60]) test(`going back ${minutes} minutes shows every line and picture, and what’s far away isn’t kept`, async (t) => {
  byHand(t)
  serve(film('S_TEXT/UTF8', everyTen(80, (i) => `Line ${i}`)))
  const text = new FileSubtitles(session, { Index: 3 })
  await text.open()
  for (let at = 0; at <= 4000; at += 20) await pass(t, 0.6, () => text.near(at))
  assert.ok(text.lines.length < 45)
  const from = 4000 - minutes * 60, near = Math.floor(from / 10)
  await pass(t, 5, () => text.near(from))
  for (let i = near; i < near + 9; i++) assert.equal(text.lines.filter((x) => x.words === `Line ${i}`).length, 1)
  // One page brings a picture and the next takes it away.
  serve(film('S_HDMV/PGS', everyTen(80, (i) => (i % 2 ? gone : shown)).concat(everyTen(80, (i) => (i % 2 ? gone : shown)).map((x) => Object.assign({}, x, { time: x.time + 5000 }))).sort((a, b) => a.time - b.time)))
  const pictures = new FileSubtitles(session, { Index: 3 }), look = (at) => { pictures.near(at); return pictures.pictureAt(at) }
  await pictures.open()
  let most = 0
  for (let at = 0; at <= 4000; at += 20) { await pass(t, 0.6, () => look(at)); most = Math.max(most, pages(pictures)) }
  assert.ok(most <= 212, `${most} pages`)
  await pass(t, 5, () => look(from))
  for (let at = from; at < from + 80; at += 5) assert.equal(!!look(at + 2), Math.floor(at / 10) % 2 === 0, `picture at ${at + 2}`)
})
test('a picture that stays for minutes isn’t taken away when room is made', async (t) => {
  byHand(t)
  // Many pages ahead of one that was put up long ago.
  serve(film('S_HDMV/PGS', [{ time: 1000, duration: 1, data: shown }].concat(Array.from({ length: 260 }, (x, i) => ({ time: 200000 + i * 300, duration: 1, data: gone })))))
  const subtitles = new FileSubtitles(session, { Index: 3 })
  await subtitles.open()
  for (let at = 1; at < 199; at++) await pass(t, 0.4, () => { subtitles.near(at); assert.equal(!!subtitles.pictureAt(at), pages(subtitles) > 0, `at ${at}`) })
  assert.ok(pages(subtitles) > 200)
  assert.equal(subtitles.pictureAt(198).parts.length, 1)
})

const source = Object.assign({}, session.source, { Protocol: 'File' }), text = { Index: 3, Codec: 'subrip' }, pictures = { Index: 3, Codec: 'PGSSUB' }
const screen = () => new Subtitles(document.createElement('div'), document.createElement('canvas'))
for (const [name, trouble] of Object.entries(TROUBLE)) test(`subtitles are there soon after a start in which every request ${name}`, async (t) => {
  byHand(t)
  for (const [codec, stream, data] of [['S_TEXT/UTF8', text, () => 'Hello'], ['S_HDMV/PGS', pictures, () => shown]]) {
    let isGone = true, given = 0
    const asked = serve(film(codec, everyTen(2, data)), (signal) => (isGone ? trouble(signal) : null)), it = screen()
    it.use({ item: session.item, source }, stream, () => { given++ })
    await pass(t, 14, () => it.at(1))
    isGone = false
    await pass(t, 16, () => it.at(1))
    assert.equal(given, 0)
    assert.ok(it.file, codec)
    assert.ok(codec === 'S_HDMV/PGS' ? pages(it.file) : it.words === 'Hello')
    assert.equal(asked.filter((x) => typeof x === 'string').length, 0, 'the server isn’t asked to read the film')
  }
})
test('what can’t be read in the file is given up at once, and text comes from the server', async (t) => {
  byHand(t)
  const some = everyTen(2, () => 'x')
  for (const [file, trouble] of [[film('S_TEXT/UTF8', []), null], [film('S_VOBSUB', some), null], [bytes(el(0x1a45dfa3, el(0x4282, 'matroska')), el(0x18538067, el(0x1f43b675, el(0xe7, 0)))), null], [film('S_TEXT/UTF8', some), WHOLE], [bytes('RIFF'), null]]) {
    let given = 0, asked = serve(file, trouble || undefined)
    screen().use({ item: session.item, source }, pictures, () => { given++ })
    await settle()
    assert.equal(given, 1)
    asked = serve(file)
    if (trouble) globalThis.fetch = ((answer) => async (url, options) => (options.headers.Range ? trouble() : answer(url, options)))(globalThis.fetch)
    const it = screen()
    it.use({ item: session.item, source }, text, () => { given++ })
    await settle()
    it.at(1)
    assert.equal(it.words, 'From the server')
    assert.equal(given, 1)
  }
})
test('trouble that the server keeps having isn’t waited for all film long', async (t) => {
  byHand(t)
  let given = 0
  const answer = () => { const real = globalThis.fetch; globalThis.fetch = async (url, options) => (options.headers.Range ? { status: 500, headers: { get: () => null } } : real(url, options)) }
  serve(bytes()); answer()
  const it = screen(), other = screen()
  it.use({ item: session.item, source }, text, () => { given++ })
  other.use({ item: session.item, source }, pictures, () => { given++ })
  await pass(t, 10, () => it.at(1))
  assert.deepEqual([it.words, given], ['', 0])
  await pass(t, 10, () => it.at(1))
  assert.deepEqual([it.words, given], ['From the server', 1])
})
test('nothing is asked for any more once the film is left or another track is on', async (t) => {
  byHand(t)
  let given = 0, isGone = true, opened = 0
  const asked = serve(film('S_HDMV/PGS', everyTen(2, () => shown)), (signal, from) => { if (!from) opened++; return isGone ? TROUBLE['is refused']() : null }), it = screen(), use = (stream) => it.use({ item: session.item, source }, stream, () => { given++ })
  use(pictures)
  await pass(t, 3, () => it.at(1))
  it.stop()
  asked.length = 0
  await pass(t, 30, () => {})
  assert.deepEqual(asked, [])
  use(pictures)
  await pass(t, 3, () => it.at(1))
  use(null)
  asked.length = 0
  await pass(t, 30, () => it.at(1))
  assert.deepEqual(asked, [])
  // Only the last of two is tried again.
  use(pictures); use(text)
  await settle()
  const { turn } = it
  isGone = false
  opened = 0
  await pass(t, 2, () => it.at(1))
  assert.equal(it.turn, turn)
  assert.ok(it.file)
  assert.equal(opened, 1)
  assert.equal(given, 0)
})

// In the player

/** A clock moved by hand. Node's own one loses another timer when one that has gone off already is cleared, which the app does. */
function clock() {
  const real = [setTimeout, setInterval, clearTimeout, clearInterval, Date.now], timers = new Set()
  let now = 1e12
  const add = (isAgain) => (work, ms = 0) => { const one = { at: now + ms, work, every: isAgain ? ms : 0 }; timers.add(one); return one }
  globalThis.setTimeout = add(false); globalThis.setInterval = add(true); globalThis.clearTimeout = globalThis.clearInterval = (x) => timers.delete(x); Date.now = () => now
  return {
    tick(ms) { now += ms; for (const x of Array.from(timers).sort((a, b) => a.at - b.at)) if (x.at <= now && timers.has(x)) { if (x.every) x.at += x.every; else timers.delete(x); x.work() } },
    end() { [globalThis.setTimeout, globalThis.setInterval, globalThis.clearTimeout, globalThis.clearInterval, Date.now] = real },
  }
}
const SHOWN = { Type: 'Subtitle', Index: 3, Codec: 'subrip', Language: 'eng' }, DRAWN = Object.assign({}, SHOWN, { Codec: 'PGSSUB' })
/** A TV that can play one film of five minutes, with a line or a picture every ten seconds and the place to go on at 31. `go` lets time pass, and `hold` keeps back what's asked of the file until `release`. The server draws a subtitle that the TV has no use for, or does what `draws` says instead. */
let sets = 0
function set(t, { stream = SHOWN, video = 'SDR', container = 'mkv', usual = 3, isGone = () => null, file = null, hasWords = true, draws = 'well' } = {}) {
  const time = clock()
  useAccount({ base: 'http://server', user: 'u', token: 't', version: '10.8.10', userName: 'Someone' })
  const plane = new FakePlane(), held = [], signals = []
  const n = ++sets
  let isHeld = false
  const it = {
    plane, held, signals, opened: 0, item: (id = 'film', at = 31) => ({ Id: `${id} ${n}`, Type: 'Movie', Name: id, RunTimeTicks: 300e7, UserData: { PlaybackPositionTicks: at * 1e7 } }),
    go: async (ms) => { for (let left = ms; left > 0; left -= 5) { await settle(); time.tick(5) } await settle() },
    hold: () => { isHeld = true }, release: async () => { isHeld = false; held.splice(0).forEach((x) => x()); await settle() },
  }
  it.asked = serve(file || film(isPictures(stream) ? 'S_HDMV/PGS' : 'S_TEXT/UTF8', everyTen(5, (i) => (i ? isPictures(stream) ? shown : `Line ${i}` : 'x'.repeat(100000)))), async (signal, from) => { signals.push(signal); if (!from) it.opened++; if (isHeld) await new Promise((resolve) => held.push(resolve)); return isGone() })
  globalThis.webapis = { avplay: plane }
  const read = globalThis.fetch, source = { Id: 'a', Container: container, Protocol: 'File', SupportsDirectPlay: true, DefaultSubtitleStreamIndex: usual, MediaStreams: [{ Type: 'Subtitle', Index: 0, Codec: 'subrip', Language: 'fre', IsExternal: true }, { Type: 'Video', Index: 1, VideoRangeType: video }, { Type: 'Audio', Index: 2 }, stream] }
  const answer = (url, body) => {
    if (/Stream\.js/.test(url)) return hasWords ? { TrackEvents: [] } : null
    if (!/PlaybackInfo/.test(url)) return { Id: 'a', Type: 'Movie', MediaSources: [source] }
    const { SubtitleStreamIndex: index, EnableDirectPlay, DeviceProfile } = JSON.parse(body), one = source.MediaStreams.find((x) => x.Index === index && x.Type === 'Subtitle')
    const isDrawn = !!one && (isPictures(one) || !DeviceProfile.SubtitleProfiles.length)
    if (isDrawn && draws === 'not') return { ErrorCode: 'NoCompatibleStream' }
    return { PlaySessionId: 'x', MediaSources: [Object.assign({}, source, { SupportsDirectPlay: !isDrawn && EnableDirectPlay, TranscodingUrl: isDrawn ? `/${draws === 'badly' ? 'broken' : 'drawn'}.m3u8?subtitle=${index}` : EnableDirectPlay ? undefined : '/copied.m3u8' })] }
  }
  let starts = 0
  globalThis.fetch = async (url, options) => {
    if (options.headers.Range) return read(url, options)
    // A film that starts over and over would leave no time for anything else here, the test's own limit included. So it gets no answer after a while, and the count is wrong.
    if (/PlaybackInfo/.test(url) && ++starts > 50) return new Promise(() => {})
    const found = answer(url, options.body)
    return { ok: !!found, status: found ? 200 : 404, text: async () => JSON.stringify(found) }
  }
  app.pressedAt = 0
  it.end = async () => { if (app.player) app.player.leave(); player.drop(true); await it.release(); await settle(); time.end() }
  t.after(async () => { await it.end(); delete globalThis.webapis; picked.of = null })
  return it
}
const isPictures = (stream) => stream.Codec === 'PGSSUB'

const UNREADABLE = {
  'pictures that aren’t in the film’s index': { stream: DRAWN, file: film('S_HDMV/PGS', []) },
  'a file of pictures next to the film': { stream: Object.assign({}, DRAWN, { IsExternal: true }) },
  'lines nobody can read': { file: film('S_TEXT/UTF8', []), hasWords: false },
  'a file of lines that’s gone': { stream: Object.assign({}, SHOWN, { IsExternal: true }), hasWords: false },
}
for (const [name, change] of Object.entries(UNREADABLE)) test(`${name}, picked by hand, are drawn by the server or left out, and the film doesn’t start over and over`, async (t) => {
  for (const draws of ['well', 'badly', 'not']) {
    const tv = set(t, Object.assign({ usual: -1, draws }, change)), { plane } = tv, opened = () => plane.calls.filter((x) => x === 'open').length
    player.play(tv.item())
    await tv.go(1000)
    const film = app.player
    assert.deepEqual([plane.state, opened(), film.session.subtitle], ['PLAYING', 1, null])
    film.pickSubtitle(film.session.subtitles.find((x) => x.Index === 3))
    await tv.go(30000)
    assert.equal(app.player, film, 'the film is still on')
    assert.equal(plane.state, 'PLAYING')
    assert.equal(film.now, 31)
    if (draws !== 'well') {
      assert.deepEqual([opened(), film.session.subtitle, film.session.isDirect], [draws === 'badly' ? 3 : 2, null, true])
      await tv.end()
      continue
    }
    assert.match(plane.url, /drawn\.m3u8\?subtitle=3/)
    assert.deepEqual([opened(), film.session.subtitle.Index], [2, 3])
    // It stays so at another quality, and the file itself is played again without subtitles.
    film.again({ bitrate: 20000000, tries: 0 })
    await tv.go(30000)
    assert.match(plane.url, /drawn\.m3u8\?subtitle=3/)
    assert.equal(opened(), 3)
    film.pickSubtitle(null)
    await tv.go(30000)
    assert.deepEqual([opened(), film.session.subtitle, film.session.isDirect], [4, null, true])
    await tv.end()
  }
})
test('lines that can be read aren’t drawn by the server', async (t) => {
  const tv = set(t, { usual: -1 })
  player.play(tv.item())
  await tv.go(1000)
  app.player.pickSubtitle(app.player.session.subtitles.find((x) => x.Index === 3))
  await tv.go(1000)
  assert.equal(app.player.subtitles.words, 'Line 3')
  assert.equal(tv.plane.calls.filter((x) => x === 'open').length, 1)
})

// Reading ahead, before OK

for (const stream of [SHOWN, DRAWN]) test(`${isPictures(stream) ? 'pictures' : 'lines'} of a film that was opened ahead are there with the film`, async (t) => {
  const tv = set(t, { stream })
  player.ready(tv.item(), true)
  await tv.go(5)
  assert.ok(tv.plane.isSeeking)
  assert.deepEqual(tv.asked, [], 'the film goes first')
  await tv.go(5)
  assert.equal(tv.plane.state, 'READY')
  assert.ok(tv.asked.length > 0)
  tv.hold()
  player.play(tv.item())
  await tv.go(200)
  // Nothing has been answered since.
  assert.equal(tv.plane.state, 'PLAYING')
  const { subtitles } = app.player
  assert.ok(isPictures(stream) ? subtitles.picture : subtitles.words === 'Line 3')
  assert.equal(tv.opened, 1)
})
test('titles that are only passed have nothing read, and one that’s left is let go', async (t) => {
  const tv = set(t)
  for (const id of ['a', 'b', 'c']) { app.pressedAt = Date.now(); player.ready(tv.item(id), true); await tv.go(400) }
  assert.deepEqual(tv.asked, [])
  tv.hold()
  await tv.go(600)
  assert.equal(tv.asked.length, 1)
  assert.equal(tv.signals[0].aborted, false)
  player.ready(tv.item('d'), true)
  assert.equal(tv.signals[0].aborted, true)
  await tv.release()
  // Only the next one's.
  await tv.go(5)
  assert.equal(tv.opened, 1)
  await tv.go(50)
  assert.equal(tv.opened, 2)
  const all = tv.asked.length
  await tv.go(20000)
  assert.equal(tv.asked.length, all, 'nothing more until it’s played')
})
test('OK while the subtitles are being read waits for them and doesn’t ask again', async (t) => {
  const tv = set(t)
  tv.hold()
  player.ready(tv.item(), true)
  await tv.go(1000)
  assert.deepEqual(tv.asked, [65536])
  player.play(tv.item())
  await tv.go(400)
  assert.equal(app.player.subtitles.words, '')
  await tv.release()
  await tv.go(400)
  assert.equal(app.player.subtitles.words, 'Line 3')
  assert.equal(tv.opened, 1)
})
test('leaving the film stops what’s being read of it', async (t) => {
  const { AbortController } = globalThis
  for (const [isAhead, canStop] of [[true, true], [false, true], [true, false]]) {
    const tv = set(t)
    // Sets from before 2020 can't stop a request.
    globalThis.AbortController = canStop ? AbortController : undefined
    tv.hold()
    if (isAhead) { player.ready(tv.item(), true); await tv.go(1000) }
    player.play(tv.item())
    await tv.go(400)
    assert.deepEqual(tv.asked, [65536])
    app.player.leave()
    if (canStop) assert.equal(tv.signals[0].aborted, true)
    await tv.release()
    await tv.go(20000)
    assert.deepEqual(tv.asked, [65536])
    await tv.end()
  }
  globalThis.AbortController = AbortController
})
test('a line that was gone while a title’s page was open isn’t held against the subtitles', async (t) => {
  let isGone = true
  const tv = set(t, { isGone: () => (isGone ? TROUBLE['is refused']() : null) })
  player.ready(tv.item(), true)
  await tv.go(20000)
  assert.equal(tv.asked.length, 1, 'it isn’t tried again for a title nobody plays')
  isGone = false
  player.play(tv.item())
  await tv.go(400)
  assert.equal(app.player.subtitles.words, 'Line 3')
})
test('what was read ahead is used from another place in the film too', async (t) => {
  const tv = set(t)
  player.ready(tv.item(), true)
  await tv.go(1000)
  assert.equal(tv.opened, 1)
  player.play(tv.item(), { from: 201 })
  await tv.go(600)
  assert.equal(app.player.subtitles.words, 'Line 20')
  assert.equal(tv.opened, 1)
})
test('nothing is read ahead where nothing is opened, without subtitles, or for those that aren’t in the film', async (t) => {
  const none = async (change, opens = true, isQuiet = false) => {
    const tv = set(t, change)
    player.ready(tv.item(), opens, isQuiet)
    await tv.go(2000)
    assert.deepEqual(tv.asked, [], JSON.stringify([change, opens, isQuiet]))
    await tv.end()
  }
  await none({}, false)
  await none({ video: 'HDR10' }, true, true)
  await none({ usual: 0 })
  await none({ container: 'mp4' })
  const off = set(t)
  pick(off.item(), { subtitle: null, isOff: true })
  player.ready(off.item(), true)
  await off.go(2000)
  assert.deepEqual(off.asked, [])
  await off.end()
  const tv = set(t, { usual: 0 })
  // The language of the last episode counts more than the server's usual one.
  pick(tv.item(), { subtitle: { Language: 'eng' }, isOff: false })
  player.ready(tv.item(), true)
  await tv.go(2000)
  assert.ok(tv.asked.length > 0)
})

test('the index is read in two requests, and the nearest lines first', async (t) => {
  byHand(t)
  // The first line is as long as everything else in a film, and someone speaks every two seconds.
  const asked = serve(film('S_TEXT/UTF8', Array.from({ length: 100 }, (x, i) => ({ time: i * 2000, duration: 1500, data: i ? `Line ${i}` : 'x'.repeat(200000) })))), subtitles = new FileSubtitles(session, { Index: 3 })
  assert.equal(await subtitles.open(), true)
  assert.equal(asked.length, 2)
  assert.equal(asked[0], 65536)
  assert.ok(asked[1] < 65536)
  subtitles.near(102)
  await settle()
  assert.equal(subtitles.lines.length, 6)
  for (const at of [98, 100, 102, 104, 106]) assert.ok(subtitles.lines.some((x) => x.start === at), `the line at ${at}`)
})
test('what’s on screen comes before six that are nearer', async (t) => {
  byHand(t)
  const soon = [1000, 1100, 2500, 2600, 4000, 4100].map((x) => ({ time: 60000 + x, duration: 50 })), long = { time: 55000, duration: 8000, data: 'Still here' }
  for (const [codec, blocks, words] of [
    ['S_TEXT/UTF8', [long], ['Still here']],
    // Two at once, where the index says how long they stay.
    ['S_TEXT/UTF8', [Object.assign({ isSaid: true }, long), { time: 59500, duration: 900, data: 'And this' }], ['Still here', 'And this']],
    ['S_HDMV/PGS', [Object.assign({}, long, { data: shown })], []],
  ]) {
    const asked = serve(film(codec, blocks.concat(soon.map((x) => Object.assign({ data: words.length ? 'Soon' : gone }, x))))), subtitles = new FileSubtitles(session, { Index: 3 })
    await subtitles.open()
    subtitles.near(60)
    await settle()
    if (words.length) assert.deepEqual(subtitles.lines.filter((x) => x.start < 60).map((x) => x.words).sort(), words.slice().sort())
    else assert.ok(subtitles.pictureAt(60))
    assert.ok(asked.length <= 2 + 1 + 6, `${asked.length} requests`)
  }
})
test('a list of tracks that goes on after the start of the file is put together', async (t) => {
  byHand(t)
  const asked = serve(film('S_TEXT/UTF8', everyTen(5, (i) => `Line ${i}`), [el(0x63a2, 'x'.repeat(90000))])), subtitles = new FileSubtitles(session, { Index: 3 })
  assert.equal(await subtitles.open(), true)
  assert.equal(asked.length, 3)
  assert.ok(asked[1] < 40000, 'only what’s missing')
  subtitles.near(1)
  await settle()
  assert.equal(subtitles.lines[0].words, 'Line 0')
})

// Long indexes

const TRACKS = 14, wide = { item: { Id: 'a' }, length: 7000, source: { Id: 'a', Container: 'mkv', MediaStreams: Array.from({ length: 2 + TRACKS }, (x, Index) => ({ Index })) } }
/** Nearly two hours in which someone speaks every seven seconds in each of 14 tracks, with an index of 500 KB. `has` leaves lines out of it, `order` moves its entries, and with `isPictures` each is a picture that stays until the next. */
function longFilm({ has = () => true, order = (cues) => cues, isPictures = false, page = () => shown } = {}) {
  const info = el(0x1549a966, el(0x2ad7b1, number(1000000, 3))), tracks = el(0x1654ae6b, track(1, 1, 'V_MPEGH/ISO/HEVC'), track(2, 2, 'A_AC3'), ...Array.from({ length: TRACKS }, (x, i) => track(3 + i, 17, isPictures ? 'S_HDMV/PGS' : 'S_TEXT/UTF8')))
  const seek = (at) => el(0x114d9b74, el(0x4dbb, el(0x53ab, 0x1c, 0x53, 0xbb, 0x6b), el(0x53ac, number(at, 4)))), clusters = [], cues = []
  let at = seek(0).length + info.length + tracks.length
  for (let i = 0; i < 1000; i++) {
    const inside = [el(0xe7, number(i * 7000, 4))], start = at
    cues.push({ time: i * 7000, track: 1, at, relative: 0 })
    for (let n = 3; n < 3 + TRACKS; n++) {
      if (has(n, i)) cues.push({ time: i * 7000 + n * 100, track: n, at, relative: inside.reduce((a, x) => a + x.length, 0) })
      inside.push(el(0xa0, el(0xa1, 0x80 + n, 0, 0, 0, isPictures ? page(n, i) : `Track ${n} line ${i}`), el(0x9b, number(5000, 2))))
    }
    clusters.push(el(0x1f43b675, ...inside)); at = start + clusters[i].length
  }
  const index = order(cues).map((x) => x === null ? el(0xec, 0) : el(0xbb, el(0xb3, number(x.time, 4)), el(0xb7, el(0xf7, x.track), el(0xf1, number(x.at, 4)), el(0xf0, number(x.relative, 4)))))
  return bytes(el(0x1a45dfa3, el(0x4282, 'matroska')), el(0x18538067, seek(at), info, tracks, ...clusters, el(0x1c53bb6b, ...index)))
}
/** The line of a track that's on screen `after` seconds after the one numbered `i` begins. */
const lineAt = (subtitles, n, i, after = 1) => { const now = i * 7 + n / 10 + after; return subtitles.lines.filter((x) => now >= x.start && now < x.end).map((x) => x.words).join() }

test('a sparse picture track keeps its last display across index boundaries', async (t) => {
  byHand(t)
  // A new position for the object and palette from an earlier page.
  const moved = bytes(segment(0x16, number(1920, 2), number(1080, 2), 0x10, 0, 2, 0, 0, 0, 1, 0, 7, 0, 0, number(240, 2), number(900, 2)), segment(0x80))
  const entries = { 3: [300, 530], 4: [100], 5: [300, 490, 530], 6: [530] }
  const file = longFilm({ isPictures: true, has: (n, i) => !entries[n] || entries[n].includes(i), page: (n, i) => i === 530 ? gone : n === 5 && i === 490 ? moved : shown })
  for (const [track, start, x] of [[3, 3500, 100], [4, 710, 100], [5, 3500, 240], [6, 3500, null]]) {
    let reads
    const asked = serve(file, () => {
      // Lose the first backward request after the jump. The new window alone cannot tell what to draw.
      if (reads !== undefined && ++reads === 2) throw new TypeError('Failed to fetch')
    }), subtitles = new FileSubtitles(Object.assign({}, wide), { Index: track - 1 })
    assert.equal(await comes(t, subtitles.open(start)), true)
    const look = async (at) => {
      await pass(t, 2, () => subtitles.near(at))
      const picture = subtitles.pictureAt(at)
      return picture && picture.parts[0].x
    }
    if (start < 3500) {
      assert.equal(await look(start), x)
      reads = 0
      await pass(t, 0.4, () => subtitles.near(3500))
      assert.equal(reads, 2)
      assert.equal(subtitles.pictureAt(3500), null)
    }
    assert.equal(await look(3500), x, `track ${track} at 3500`)
    if (track === 3 || track === 5) {
      assert.ok(asked.every((length) => length <= 131072), `read the whole index: ${asked}`)
      assert.equal(await look(3711), null)
      assert.equal(await look(3500), x)
    }
    subtitles.close()
  }
})

test('padding after the first picture does not hide it, even after a jump back', async (t) => {
  byHand(t)
  const asked = serve(longFilm({ isPictures: true, has: (n, i) => n !== 3 || i === 0, order: (cues) => [cues[0], cues[1], null, ...cues.slice(2)] }))
  const subtitles = new FileSubtitles(Object.assign({}, wide), { Index: 2 })
  assert.equal(await comes(t, subtitles.open(1)), true)
  await pass(t, 1, () => subtitles.near(1))
  assert.ok(subtitles.pictureAt(1))
  assert.ok(!subtitles.part.isAll)
  asked.length = 0
  // The first request is on its way, but the rest of that distant index is no longer wanted.
  subtitles.near(6800)
  subtitles.near(1)
  await pass(t, 1, () => subtitles.near(1))
  assert.ok(subtitles.pictureAt(1))
  assert.ok(asked.filter((length) => length === 131072).length <= 2, `unnecessary reads: ${asked}`)
})

test('of a long index only what’s near is read, and another track needs no more of it', async (t) => {
  byHand(t)
  const asked = serve(longFilm()), film = Object.assign({}, wide), one = new FileSubtitles(film, { Index: 2 }), sum = () => asked.reduce((a, x) => a + x, 0)
  assert.equal(await comes(t, one.open(3500)), true)
  assert.ok(sum() <= 65536 + 2 * 131072, `${sum()} bytes`)
  // On from there, then back to the start, to the end, and to the middle again.
  for (const [from, to] of [[500, 700], [0, 30], [985, 999], [499, 505]]) for (let i = from; i <= to; i += 5) { await pass(t, 1, () => one.near(i * 7 + 1)); assert.equal(lineAt(one, 3, i), `Track 3 line ${i}`) }
  one.close()
  asked.length = 0
  const other = new FileSubtitles(film, { Index: 9 })
  assert.equal(await comes(t, other.open(3500)), true)
  await pass(t, 1, () => other.near(3501))
  assert.equal(lineAt(other, 10, 500), 'Track 10 line 500')
  assert.ok(asked.every((x) => x === 2048), `${asked}`)
})
const ORDERS = { 'by track': (cues) => cues.slice().sort((a, b) => a.track - b.track || a.time - b.time), 'from the end to the start': (cues) => cues.slice().reverse(), 'with some half a minute late': (cues) => { const all = cues.slice(); all.splice(8064, 0, ...all.splice(8000, 20)); return all }, 'nearly in order': (cues) => cues.flatMap((x, i) => (i % 9 ? [] : cues.slice(i, i + 9).reverse())) }
for (const [name, order] of Object.entries(ORDERS)) test(`every line is found in an index ${name}`, async (t) => {
  byHand(t)
  serve(longFilm({ order }))
  const subtitles = new FileSubtitles(Object.assign({}, wide), { Index: 5 })
  assert.equal(await comes(t, subtitles.open(0)), true)
  for (const i of [0, 520, 530, 535, 540, 990, 300]) { await pass(t, 2, () => subtitles.near(i * 7 + 1)); assert.equal(lineAt(subtitles, 6, i), `Track 6 line ${i}`) }
})
const near = (subtitles, time) => subtitles.lines.filter((x) => Math.abs(x.start - time) < 100).length
for (const [name, trouble, seconds] of Object.entries(TROUBLE).map((x) => [...x, 5]).concat([['is told there’s no such file', MISSING, 5], ['is told so just once', MISSING, 0]])) test(`after a jump during which every request ${name}, lines and pictures of the new place come, and no old picture`, async (t) => {
  byHand(t)
  for (const isPictures of [false, true]) {
    let isGone = false
    serve(longFilm({ isPictures }), (signal) => { if (!isGone) return null; if (!seconds) isGone = false; return trouble(signal) })
    const one = new FileSubtitles(Object.assign({}, wide), { Index: 2 }), isThere = (i) => (isPictures ? !!one.pictureAt(i * 7 + 1) : lineAt(one, 3, i) === `Track 3 line ${i}`)
    assert.equal(await comes(t, one.open(300)), true)
    await pass(t, 3, () => one.near(301))
    assert.ok(isThere(42))
    isGone = true
    await pass(t, seconds || 1, () => { one.near(4901); assert.equal(one.pictureAt(4901), null) })
    assert.ok(!isThere(700))
    isGone = false
    // A request that never has an answer takes seventeen seconds to end, with as much as it asked for.
    await pass(t, 20, () => one.near(4901))
    assert.ok(isThere(700))
    // Playing on from there, to where the index has to be read again.
    for (let i = 700; i < 990; i += 5) { await pass(t, 0.6, () => one.near(i * 7 + 1)); assert.ok(isThere(i), `${i}`) }
  }
})
test('what’s on screen stays when an index turns out not to be in order, and isn’t fetched again', async (t) => {
  byHand(t)
  // Every answer takes a second and a half of the film.
  const asked = serve(longFilm({ order: ORDERS['with some half a minute late'] }), () => new Promise((resolve) => setTimeout(resolve, 300))), one = new FileSubtitles(Object.assign({}, wide), { Index: 2 })
  assert.equal(await comes(t, one.open(2100)), true)
  let at = 2100
  await pass(t, 3, () => one.near(at))
  const part = one.part, before = asked.length
  assert.ok(!part.isAll)
  for (; at < 3700; at++) { await pass(t, 0.2, () => one.near(at)); const i = Math.floor((at - 0.3) / 7); if (at < i * 7 + 5.3) assert.equal(lineAt(one, 3, i, at - i * 7 - 0.3), `Track 3 line ${i}`, `at ${at}`) }
  assert.ok(one.part.isAll)
  assert.ok(asked.slice(before).filter((x) => x === 2048).length <= 1600 / 7 + 6, `${asked.length - before} requests for ${Math.round(1600 / 7)} lines`)
})
test('of two jumps in a row, only the lines of the second place are read', async (t) => {
  byHand(t)
  const held = []
  let isHeld = false
  serve(longFilm(), () => (isHeld ? new Promise((resolve) => held.push(resolve)) : null))
  const one = new FileSubtitles(Object.assign({}, wide), { Index: 2 })
  assert.equal(await comes(t, one.open(300)), true)
  await pass(t, 3, () => one.near(300))
  isHeld = true
  one.near(3000)
  await settle()
  assert.equal(held.length, 1)
  one.near(5500)
  let most = 0
  for (let i = 0; i < 20; i++) { held.splice(0).forEach((x) => x()); await pass(t, 0.2, () => one.near(5500)); most = Math.max(most, near(one, 3000)) }
  assert.equal(most, 0)
  assert.ok(near(one, 5500) > 6)
})
test('a track with the odd line is told from one that has no place in the index', async (t) => {
  byHand(t)
  serve(longFilm({ has: (n, i) => n > 4 || (n === 4 && i % 400 === 350) }))
  const film = Object.assign({}, wide), odd = new FileSubtitles(film, { Index: 3 }), none = new FileSubtitles(film, { Index: 2 })
  assert.equal(await comes(t, odd.open(300)), true)
  await pass(t, 1, () => odd.near(2400))
  assert.equal(lineAt(odd, 4, 350), 'Track 4 line 350')
  assert.equal(await comes(t, none.open(300)), false)
})
test('subtitles are found in clusters with any kind of head, and in simple blocks', async (t) => {
  byHand(t)
  // What comes before a block can look like the start of one that ends up at the same track, with a size that makes no sense.
  const before = { false: [0xa0, 0x01, 0], true: [0xa3, 0x03, 0x20, 0x80, 0, 0] }
  for (let length = 1; length <= 8; length++) for (const isSimple of [false, true]) for (const isMisleading of [false, true]) {
    const file = film('S_TEXT/UTF8', [{ time: 1000, duration: 2000, data: 'Hello' }]), at = file.findIndex((x, i) => x === 0x1f && file[i + 1] === 0x43 && file[i + 2] === 0xb6 && file[i + 3] === 0x75)
    // Here the size of the cluster takes five bytes, and its first block comes after a clock of seven.
    const size = file.slice(at + 5, at + 9).reduce((a, x) => a * 256 + x, 0), inside = file.slice(at + 9, at + 9 + size), short = number(length > 1 ? size : 0x7f, length)
    short[0] |= 0x80 >> (length - 1)
    if (isSimple) { const block = bytes(0x83, 0, 0, 0x80, 'Hello'); inside.set(bytes(0xa3, 0x80 + block.length, block), 7) }
    if (isMisleading) inside.set(before[isSimple], 7 - before[isSimple].length)
    serve(bytes(new Array(at).fill(0), file.slice(at, at + 4), short, inside))
    const subtitles = new FileSubtitles(session, { Index: 3 })
    Object.assign(subtitles, { file: { base: at, tick: 0.001 }, info: { number: 3, codec: 'S_TEXT/UTF8' } })
    const cue = { time: 1, duration: 2, cluster: 0, relative: 7 }
    await subtitles.read(cue)
    assert.deepEqual(cue.line, { start: 1, end: 3, words: 'Hello' }, `${length} ${isSimple} ${isMisleading}`)
  }
})
test('a page that only clears the screen costs little, and a picture that belongs to another place isn’t shown', async (t) => {
  byHand(t)
  const asked = serve(film('S_HDMV/PGS', [{ time: 1000, duration: 1, data: shown }, { time: 5000, duration: 1, data: gone }, { time: 120000, duration: 1, data: shown }, { time: 125000, duration: 1, data: gone }])), subtitles = new FileSubtitles(session, { Index: 3 })
  await subtitles.open(0)
  asked.length = 0
  await pass(t, 1, () => subtitles.near(2))
  assert.deepEqual(asked, [49152, 2048])
  assert.equal(subtitles.pictureAt(2).parts.length, 1)
  // After a jump nothing is known yet of what's shown there.
  assert.equal(subtitles.pictureAt(127), null)
  await pass(t, 1, () => subtitles.near(122))
  assert.equal(subtitles.pictureAt(122).parts.length, 1)
  assert.equal(subtitles.pictureAt(127), null)
})
