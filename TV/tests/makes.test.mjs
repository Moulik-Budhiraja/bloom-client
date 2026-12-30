// What LG's and Android's TVs do in their own way.
import './setup.mjs'
import { test } from 'node:test'
import assert from 'node:assert/strict'

const { lgVersion, deviceName, ownAddress } = await import('../src/tv.js')
const { abilities, ElementEngine, lgAbilities } = await import('../src/engines.js')
const { find, pointAt } = await import('../src/pointer.js')

/** The Android app, as far as the page knows it. */
function android(t, more = {}) {
  // Java takes a number for a number only.
  const calls = [], note = (name) => (id, ...values) => { assert.equal(typeof id, 'number'); calls.push([name, id, ...values]) }
  globalThis.BloomTV = Object.assign({ position: () => 12000, name: () => 'Sony TV', address: () => '10.0.0.5', abilities: () => JSON.stringify({ video: 'h264,hevc', audio: 'aac,eac3', width: 3840, streamAudio: 'eac3,aac,mp3' }), getVolume: () => 40 }, Object.fromEntries(['open', 'play', 'pause', 'seek', 'pickAudio', 'close'].map((x) => [x, note(x)])), more)
  t.after(() => { delete globalThis.BloomTV })
  return calls
}
const heard = () => { const list = []; return { list, on: { ready: () => list.push('ready'), playing: () => list.push('playing'), waiting: (is) => list.push(is ? 'waits' : 'goes on'), ended: () => list.push('ended'), failed: (words) => list.push(`failed ${words}`) } } }

test('LG says which system it has through its browser', () => {
  const agent = (n) => `Mozilla/5.0 (Web0S; Linux/SmartTV) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/${n}.0.0.0 Safari/537.36`
  assert.deepEqual([53, 68, 79, 87, 94, 108, 120, 132].map((n) => lgVersion(agent(n))), [4, 5, 6, 22, 23, 24, 25, 26])
})
test('LG has no DTS from 2020 to 2022, and AV1 from 2020 on', () => {
  assert.deepEqual([4, 5, 6, 22, 23, 25].map((v) => /dts/.test(lgAbilities(v).audio)), [true, false, false, false, true, true])
  assert.deepEqual([4, 5].map((v) => /av1/.test(lgAbilities(v).video)), [false, true])
  assert.ok(![4, 5, 23, 26].some((v) => /truehd/.test(lgAbilities(v).audio)))
})
test('the Android app says what it is, what it plays and where it is', async (t) => {
  android(t)
  assert.equal(deviceName(), 'Sony TV')
  assert.equal(abilities().audio, 'aac,eac3')
  assert.match(abilities().containers, /mkv/)
  assert.equal(await ownAddress(), '10.0.0.5')
})
test('a film on Android starts where it was left, plays, and forgets about it when closed', (t) => {
  const calls = android(t), { list, on } = heard(), engine = new ElementEngine(on)
  engine.open('http://s/film.mkv', { start: 30 })
  const { number: id } = engine.video
  assert.deepEqual(calls[0], ['open', id, 'http://s/film.mkv', 30000])
  engine.play()
  globalThis.bloomShell(id, { name: 'ready', serial: 0, duration: 90000, tracks: [{ language: 'en', enabled: true }] })
  globalThis.bloomShell(id, { name: 'playing', serial: 0 })
  assert.deepEqual(list, ['ready', 'goes on', 'playing'])
  assert.deepEqual([engine.time, engine.length], [12, 90])
  engine.close()
  globalThis.bloomShell(id, { name: 'ended', serial: 0 })
  assert.deepEqual(calls.pop(), ['close', id])
  assert.ok(!list.includes('ended'))
})
test('only the last of several seeks on Android counts', (t) => {
  android(t)
  const { list, on } = heard(), engine = new ElementEngine(on)
  engine.open('http://s/film.mkv', { start: 0 })
  const { number: id } = engine.video, say = (name, serial) => globalThis.bloomShell(id, { name, serial })
  say('ready', 0)
  engine.seek(40)
  engine.seek(60)
  say('ready', 1)
  assert.ok(engine.isSeeking)
  assert.equal(engine.time, 60)
  say('ready', 2)
  assert.ok(!engine.isSeeking)
  assert.equal(list.pop(), 'goes on')
})
test('an error of the Android player reaches the page', (t) => {
  android(t)
  const { list, on } = heard(), engine = new ElementEngine(on)
  engine.open('http://s/film.mkv', { start: 0 })
  globalThis.bloomShell(engine.video.number, { name: 'error', serial: 0, words: 'NO_DECODER' })
  assert.deepEqual([list.pop(), engine.state], ['failed NO_DECODER', 'failed'])
})
test('the sound is changed in the file only when it’s sure which one it is', (t) => {
  const calls = android(t), engine = new ElementEngine(heard().on), eng = { Language: 'eng' }, ger = { Language: 'ger' }
  engine.open('http://s/film.mkv', { start: 0 })
  const { number: id } = engine.video, tracks = (...list) => globalThis.bloomShell(id, { name: 'tracks', serial: 0, tracks: list.map((language, i) => ({ language, enabled: !i })) })
  tracks('eng', 'deu')
  assert.ok(engine.pickAudio(1, [eng, ger]))
  assert.deepEqual(calls.pop(), ['pickAudio', id, 1])
  // One of the file's three isn't there, so the places say nothing.
  tracks('eng', 'deu')
  assert.ok(engine.pickAudio(2, [eng, eng, ger]))
  assert.deepEqual(calls.pop(), ['pickAudio', id, 1])
  tracks('eng', 'deu')
  assert.ok(!engine.pickAudio(1, [eng, eng, ger]))
})
test('a film stands still while another app is up, and one that was paused stays so', (t) => {
  const calls = android(t), engine = new ElementEngine(heard().on), last = () => calls[calls.length - 1][0]
  engine.open('http://s/film.mkv', { start: 0 })
  engine.play()
  globalThis.bloomShell(engine.video.number, { name: 'ready', serial: 0 })
  globalThis.bloomShell(engine.video.number, { name: 'playing', serial: 0 })
  engine.sleep(); assert.equal(last(), 'pause')
  engine.wake(); assert.equal(last(), 'play')
  engine.pause(); engine.sleep(); engine.wake()
  assert.equal(last(), 'pause')
})
test('the pointer finds a card or a button, and the page stays where it is', () => {
  const has = (...all) => ({ contains: (x) => all.includes(x) }), focused = []
  const row = { el: has('a', 'b', 'title'), cards: new Map([[0, has('a')], [1, has('b')]]), at: 0 }, bar = { el: has('home', 'find'), list: [{ el: has('home') }, { el: has('find') }], at: 0 }
  const page = { lines: [bar, row], line: row, focus(line) { focused.push([line, line.at, this.isPointed]); this.line = line } }
  assert.equal(find(page, 'title'), null)
  assert.equal(find(page, 'elsewhere'), null)
  pointAt(page, find(page, 'b'))
  pointAt(page, find(page, 'find'))
  pointAt(page, find(page, 'find'))
  assert.deepEqual(focused, [[row, 1, true], [bar, 1, true]])
  assert.equal(page.isPointed, false)
})
