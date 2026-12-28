import test from 'node:test'
import assert from 'node:assert/strict'
import { FakePlane, wait } from './setup.mjs'
const { PlaneEngine, ElementEngine } = await import('../src/engines.js')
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
  const { plane, heard, engine: e } = engine()
  e.open('film', {})
  e.play()
  await wait(20)
  e.on.waiting = (is) => heard.push(is)
  e.seek(10); e.seek(20); e.seek(40)
  plane.on.onbufferingstart(); plane.on.onbufferingcomplete()
  assert.equal(e.isSeeking, true)
  assert.equal(e.time, 40)
  assert.deepEqual(heard, ['ready', 'playing', true])
  await wait(30)
  assert.deepEqual(plane.calls.filter((x) => /seek/.test(x)), ['seek 10000', 'seek 40000'])
  assert.deepEqual(heard, ['ready', 'playing', true, false])
  assert.equal(e.isSeeking, false)
  assert.equal(e.time, 40)
})
test('a group seek while opening replaces the resume point and only the final seek makes the TV ready', async () => {
  const { plane, heard, engine: e } = engine(), moves = []
  plane.seekTo = (ms, done) => moves.push({ ms, done })
  e.on.waiting = (is) => heard.push(is)
  e.open('film', { start: 10 })
  e.play(); e.seek(15); e.pause()
  assert.equal(e.isSeeking, true)
  assert.equal(e.time, 15)
  await wait(15)
  e.seek(20); e.seek(30)
  moves[0].done()
  assert.deepEqual(moves.map((x) => x.ms), [15000, 30000])
  assert.equal(e.isSeeking, true)
  assert.equal(e.time, 30)
  assert.deepEqual(heard, [])
  plane.at = 30125
  moves[1].done(); moves[1].done()
  assert.equal(e.isSeeking, false)
  assert.equal(e.time, 30.125)
  assert.deepEqual(heard, ['ready', false])
  assert.equal(plane.state, 'READY')
  assert.equal(e.adjustRate(1.025), false)
})
test('the TV plays once, honours Pause during a seek and ignores old seek callbacks after reopening', async () => {
  const { plane, heard, engine: e } = engine()
  e.on.ready = () => { heard.push('ready'); e.play() }
  e.open('film', {})
  e.play()
  await wait(15)
  e.play()
  assert.deepEqual(heard, ['ready', 'playing'])
  e.seek(12); e.pause()
  assert.equal(plane.state, 'PLAYING')
  await wait(15)
  assert.equal(plane.state, 'PAUSED')
  assert.equal(e.time, 12)
  let finish
  plane.seekTo = (ms, done) => { finish = done }
  e.seek(20); e.play()
  assert.equal(plane.state, 'PAUSED')
  const old = plane.on
  e.on.ready = () => heard.push('ready')
  e.open('next', {})
  finish(); old.onstreamcompleted(); old.onerror('late')
  await wait(15)
  assert.deepEqual(heard, ['ready', 'playing', 'ready'])
  assert.equal(plane.state, 'READY')
})
test('a paused TV waits for both the seek and the buffer, and a cancelled Play stays cancelled', async () => {
  const { plane, heard, engine: e } = engine()
  e.open('film', {})
  await wait(15)
  e.on.waiting = (is) => heard.push(is)
  e.seek(10); e.play(); e.pause()
  plane.on.onbufferingstart()
  await wait(15)
  assert.equal(e.isSeeking, false)
  assert.deepEqual(heard, ['ready', true])
  plane.on.onbufferingcomplete()
  assert.deepEqual(heard, ['ready', true, false])
  e.seek(20); e.play(); e.play()
  assert.equal(plane.state, 'READY')
  await wait(15)
  assert.deepEqual(heard, ['ready', true, false, true, 'playing', false])
})
test('browser playback waits for the last seek, can be aligned by rate and ignores late events', () => {
  const heard = []
  const e = new ElementEngine({ ready: () => heard.push('ready'), playing: () => heard.push('playing'), waiting: (is) => heard.push(is) })
  e.open('film', { start: 10 })
  const video = Object.assign(e.video, {
    readyState: 0, currentTime: 0, paused: true,
    play() { this.paused = false; heard.push('play') }, pause() { this.paused = true }, removeAttribute() {}, load() {},
  })
  e.play(); e.seek(20); e.pause()
  assert.equal(e.time, 20)
  assert.equal(e.isSeeking, true)
  video.readyState = 1
  video.onloadedmetadata()
  assert.equal(video.currentTime, 20)
  video.seeking = true
  video.onseeking()
  video.readyState = 4
  video.oncanplay()
  e.seek(30)
  video.onseeked()
  assert.equal(e.time, 30)
  assert.deepEqual(heard, [])
  video.seeking = false
  video.onseeked(); video.oncanplay()
  assert.deepEqual(heard, ['ready', false])
  assert.equal(e.isSeeking, false)
  e.play(); e.play()
  video.onplaying(); video.onplaying()
  assert.deepEqual(heard, ['ready', false, 'play', 'playing'])
  assert.equal(e.adjustRate(0.975), false)
  video.playbackRate = 1
  assert.equal(e.adjustRate(0.975), true)
  assert.equal(video.playbackRate, 0.975)
  assert.equal(e.adjustRate(1), true)
  Object.defineProperty(video, 'playbackRate', { set() { throw new Error('Unsupported') } })
  assert.equal(e.adjustRate(1.025), false)
  e.pause()
  video.onplaying()
  assert.equal(e.state, 'paused')
  e.close()
  video.onwaiting(); video.oncanplay(); video.onplaying()
  assert.equal(e.state, 'closed')
  assert.deepEqual(heard, ['ready', false, 'play', 'playing'])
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
  const choose = (usual, how) => (chooseSubtitle(streams, usual, how) || {}).Index
  // Without a mode of its own the TV goes by what the server chose.
  assert.equal(choose(null, {}), undefined)
  assert.equal(choose(7, {}), 7)
  assert.equal(choose(7, { isOff: true }), undefined)
  assert.equal(choose(null, { wanted: { Language: 'fre' } }), 7)
  assert.equal(choose(7, { mode: 'None' }), undefined)
  assert.equal(choose(null, { mode: 'Always', language: 'eng' }), 6)
  assert.equal(choose(null, { mode: 'Always' }), 6)
  assert.equal(choose(null, { mode: 'Default' }), undefined)
  assert.equal(choose(5, { mode: 'Default' }), 5)
  assert.equal(choose(5, { mode: 'OnlyForced', language: 'fre' }), 7)
  assert.equal(choose(5, { mode: 'OnlyForced', language: 'eng' }), undefined)
  // Words are for when the sound is in another language than the one that's read.
  assert.equal(choose(null, { mode: 'Smart', language: 'eng', spoken: { Language: 'jpn' } }), 6)
  assert.equal(choose(null, { mode: 'Smart', language: 'eng', spoken: { Language: 'eng' } }), undefined)
  assert.equal(choose(null, { mode: 'Smart', language: 'fre', spoken: { Language: 'fre' } }), 7)
  // What was picked for this title before, or that there was none.
  assert.equal(choose(6, { mode: 'Always', remembered: 5 }), 5)
  assert.equal(choose(6, { mode: 'Always', remembered: -1 }), undefined)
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
