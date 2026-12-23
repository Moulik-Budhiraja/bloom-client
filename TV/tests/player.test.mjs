import test from 'node:test'
import assert from 'node:assert/strict'
import { FakePlane, wait } from './setup.mjs'
const { PlaneEngine } = await import('../src/engines.js')
const { around, chooseAudio, chooseSubtitle, startOf } = await import('../src/session.js')
const { remove, write } = await import('../src/store.js')
const { clean } = await import('../src/subtitles.js')

function engine() {
  const plane = new FakePlane(), heard = []
  globalThis.webapis = { avplay: plane }
  const on = { ready: () => heard.push('ready'), playing: () => heard.push('playing'), waiting: () => {}, ended: () => heard.push('ended'), failed: (w) => heard.push(`failed ${w}`) }
  return { plane, heard, engine: new PlaneEngine(on) }
}

test('a film opened ahead starts where it was left once Play is pressed', async () => {
  const { plane, heard, engine: e } = engine()
  e.open('film', { start: 30, is4K: true })
  await wait(30)
  assert.deepEqual(heard, ['ready'])
  assert.deepEqual(plane.calls.slice(-3), ['open', 'SET_MODE_4K', 'seek 30000'])
  e.play()
  assert.deepEqual(heard, ['ready', 'playing'])
  assert.equal(e.time, 30)
})
test('Play pressed while a film opens is remembered', async () => {
  const { heard, engine: e } = engine()
  e.open('film', {})
  e.play()
  await wait(20)
  assert.deepEqual(heard, ['ready', 'playing'])
})
test('of several quick seeks the last one counts', async () => {
  const { plane, engine: e } = engine()
  e.open('film', {})
  e.play()
  await wait(20)
  e.seek(10); e.seek(20); e.seek(40)
  assert.equal(e.time, 40)
  await wait(30)
  assert.deepEqual(plane.calls.filter((x) => /seek/.test(x)), ['seek 10000', 'seek 40000'])
  assert.equal(e.time, 40)
})
test('a file the TV can’t read is reported once, and nothing is heard from a film that was closed', async () => {
  const first = engine()
  first.engine.open('broken', {})
  await wait(20)
  assert.deepEqual(first.heard, ['failed PLAYER_ERROR_NOT_SUPPORTED_FILE'])
  const second = engine()
  second.engine.open('film', {})
  second.engine.close()
  await wait(20)
  assert.deepEqual(second.heard, [])
})
test('the sound is matched by language when the TV leaves out tracks it can’t play', async () => {
  const { plane, engine: e } = engine()
  plane.tracks = [{ type: 'VIDEO', index: 0, extra_info: '{}' }, { type: 'AUDIO', index: 2, extra_info: '{"language":"en","channels":"6"}' }, { type: 'AUDIO', index: 3, extra_info: '{"language":"fr","channels":"6"}' }]
  e.open('film', {})
  await wait(20)
  const streams = [{ Codec: 'truehd', Language: 'eng', Channels: 8 }, { Codec: 'ac3', Language: 'eng', Channels: 6 }, { Codec: 'ac3', Language: 'fre', Channels: 6 }]
  e.play()
  assert.equal(e.pickAudio(2, streams), true)
  plane.on.oncurrentplaytime(100)
  assert.equal(plane.calls.pop(), 'AUDIO 3')
  assert.equal(e.pickAudio(0, [{ Language: 'jpn' }, { Language: 'kor' }, { Language: 'chi' }]), false)
})
test('sound chosen before the film plays is used as soon as it does, because the TV can’t change it earlier', async () => {
  const { plane, heard, engine: e } = engine()
  plane.tracks = [{ type: 'AUDIO', index: 1, extra_info: '{"language":"en"}' }, { type: 'AUDIO', index: 2, extra_info: '{"language":"ja"}' }]
  plane.sound = 1
  const streams = [{ Language: 'eng' }, { Language: 'jpn' }]
  e.open('film', {})
  await wait(20)
  assert.equal(e.pickAudio(1, streams), true)
  assert.equal(plane.calls.includes('AUDIO 2'), false)
  e.play()
  plane.on.oncurrentplaytime(100)
  assert.deepEqual(plane.calls.slice(-2), ['play', 'AUDIO 2'])
  e.pause(); e.play()
  plane.on.oncurrentplaytime(200)
  assert.equal(plane.calls.filter((x) => x === 'AUDIO 2').length, 1)
  assert.deepEqual(heard.filter((x) => /failed/.test(x)), [])
})
test('sound the TV already plays is left alone', async () => {
  const { plane, engine: e } = engine()
  plane.tracks = [{ type: 'AUDIO', index: 1, extra_info: '{"language":"en"}' }, { type: 'AUDIO', index: 2, extra_info: '{"language":"ja"}' }]
  plane.sound = 1
  e.open('film', {})
  await wait(20)
  e.pickAudio(0, [{ Language: 'eng' }, { Language: 'jpn' }])
  e.play()
  plane.on.oncurrentplaytime(100)
  assert.equal(plane.calls.pop(), 'play')
})
test('a TV that locked up while changing the sound isn’t asked to again', async () => {
  const { plane, engine: e } = engine(), streams = [{ Language: 'eng' }, { Language: 'jpn' }]
  plane.tracks = [{ type: 'AUDIO', index: 1, extra_info: '{"language":"en"}' }, { type: 'AUDIO', index: 2, extra_info: '{"language":"ja"}' }]
  plane.sound = 1
  e.open('film', {})
  await wait(20)
  e.play()
  e.pickAudio(1, streams)
  let note
  const change = plane.setSelectTrack
  plane.setSelectTrack = function (...x) { note = localStorage.getItem('changingSound'); change.apply(this, x) }
  plane.on.oncurrentplaytime(100)
  assert.equal(JSON.parse(note), 'test')
  assert.equal(localStorage.getItem('changingSound'), null)
  // The app was closed halfway, so the note is still there.
  write('changingSound', 'test')
  assert.equal(e.pickAudio(0, streams), false)
  assert.equal(e.pickAudio(1, streams), true)
  remove('changingSound')
})
test('sound the TV refuses is left to the server', async () => {
  const { plane, heard, engine: e } = engine()
  plane.tracks = [{ type: 'AUDIO', index: 1, extra_info: '{"language":"en"}' }, { type: 'AUDIO', index: 2, extra_info: '{"language":"ja"}' }]
  plane.setSelectTrack = () => { throw Object.assign(new Error('no'), { name: 'InvalidAccessError' }) }
  e.open('film', {})
  await wait(20)
  e.play()
  e.pickAudio(1, [{ Language: 'eng' }, { Language: 'jpn' }])
  plane.on.oncurrentplaytime(100)
  assert.equal(heard.pop(), 'failed InvalidAccessError')
})

const codecs = 'aac,ac3,eac3'
test('sound the TV can’t play gives way to the same language, not to another', () => {
  const streams = [{ Index: 1, Codec: 'truehd', Language: 'eng' }, { Index: 2, Codec: 'ac3', Language: 'jpn' }, { Index: 3, Codec: 'ac3', Language: 'eng', Title: 'Commentary' }, { Index: 4, Codec: 'ac3', Language: 'eng' }]
  assert.equal(chooseAudio(streams, 1, { codecs }).Index, 4)
  assert.equal(chooseAudio(streams.slice(0, 2), 1, { codecs }).Index, 1)
  assert.equal(chooseAudio(streams, 1, { codecs, language: 'jpn' }).Index, 2)
  assert.equal(chooseAudio(streams, 1, { codecs, wanted: { Language: 'eng', Title: 'Commentary' } }).Index, 3)
})
test('subtitles follow what was picked, then the settings, then the server', () => {
  const streams = [{ Index: 5, Codec: 'PGSSUB', Language: 'eng' }, { Index: 6, Codec: 'subrip', Language: 'eng' }, { Index: 7, Codec: 'subrip', Language: 'fre', IsForced: true }]
  assert.equal(chooseSubtitle(streams, null, { mode: 'default' }), null)
  assert.equal(chooseSubtitle(streams, 7, { mode: 'default' }).Index, 7)
  assert.equal(chooseSubtitle(streams, 7, { mode: 'off' }), null)
  assert.equal(chooseSubtitle(streams, null, { mode: 'always', language: 'eng' }).Index, 6)
  assert.equal(chooseSubtitle(streams, 7, { mode: 'default', isOff: true }), null)
  assert.equal(chooseSubtitle(streams, null, { mode: 'default', wanted: { Language: 'fre' } }).Index, 7)
})
test('the next episode skips copies and specials', () => {
  const list = [[0, 1], [1, 1], [1, 1], [1, 2], [2, 1]].map(([ParentIndexNumber, IndexNumber], i) => ({ Id: `${i}`, ParentIndexNumber, IndexNumber }))
  assert.equal(around(list, list[1]).after.Id, '3')
  assert.equal(around(list, list[1]).before, null)
  assert.equal(around(list, list[3]).after.Id, '4')
  assert.equal(around(list, list[4]).after, null)
  assert.equal(around(list, list[0]).after.Id, '1')
})
test('something nearly over starts again', () => {
  const at = (s) => startOf({ RunTimeTicks: 6e10, UserData: { PlaybackPositionTicks: s * 1e7 } })
  assert.equal(at(100), 100)
  assert.equal(at(5995), 0)
})
test('subtitle text keeps only its slant', () => {
  assert.equal(clean('{\\an8}<font color="red">Hi</font>\\N<i>there</i>'), 'Hi\n<i>there</i>')
  assert.equal(clean('{\\p1}m 0 0 l 10 10{\\p0}'), '')
})
