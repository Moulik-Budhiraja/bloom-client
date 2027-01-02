import { serve, until, wait, type Asked, type Media } from './setup'
import assert from 'node:assert/strict'
import { after, beforeEach, test } from 'node:test'
import type { Item } from '../src/api/types'
import { engine, loudness, movedTo, patience as retrying, playback } from '../src/player/playback'
import { abilities } from '../src/player/profile'
import { patience, sync } from '../src/player/syncplay'
import * as accounts from '../src/state/accounts'
import { change } from '../src/state/preferences'

const video = engine.video as unknown as Media
const TICKS = 10_000_000
// Like Safari, which reads the server's streams itself.
abilities().playsHls = true
const film = (Id: string, more: Partial<Item> = {}): Item => ({ Id, Name: Id, Type: 'Movie', RunTimeTicks: 600 * TICKS, UserData: { PlaybackPositionTicks: 0 }, ...more }) as Item
const channel = (Id: string): Item => ({ Id, Name: Id, Type: 'TvChannel' }) as Item
let asked: Asked[] = [], streams = 0
/** How long the server takes to say how something plays. */
let slowness = 0
/** Answers that take their time, by something in their address. */
let late: [what: string, time: number][] = []
/** Answers like a server. Everything it has open for someone is in the answers. */
function server(items: Item[], more: (one: Asked) => unknown = () => undefined) {
  asked = serve((one) => {
    const own = more(one)
    if (own !== undefined) return own
    const id = /\/Items\/([^/]+)/.exec(one.path)?.[1], item = items.find((it) => it.Id === id)
    if (one.path.endsWith('/PlaybackInfo') && item) {
      const isLive = item.Type === 'TvChannel', stream = one.body.LiveStreamId ?? (isLive ? `stream${++streams}` : undefined)
      return { PlaySessionId: `s${asked.length}`, MediaSources: [{ Id: id, RunTimeTicks: item.RunTimeTicks, Container: 'mp4', SupportsDirectPlay: !isLive, TranscodingUrl: isLive ? `/videos/${id}/live.m3u8` : undefined, RequiresClosing: isLive, LiveStreamId: stream, MediaStreams: [{ Index: 0, Type: 'Video' }, { Index: 1, Type: 'Audio' }] }] }
    }
    if (one.path.endsWith('/Items')) return { Items: items.filter((it) => one.query.get('ids')?.split(',').includes(it.Id)) }
    if (item) return item
    return one.path.startsWith('/Sessions') || one.path.startsWith('/LiveStreams') || one.path.startsWith('/Videos') || one.path.startsWith('/SyncPlay') ? new Response(null, { status: 204 }) : undefined
  })
  const answer = globalThis.fetch
  globalThis.fetch = (async (...all: Parameters<typeof fetch>) => { if (slowness && String(all[0]).includes('PlaybackInfo')) await wait(slowness); for (const [what, time] of late) if (String(all[0]).includes(what)) await wait(time); return answer(...all) }) as typeof fetch
}
const sentTo = (path: string) => asked.filter((one) => one.path === path)
const closed = () => sentTo('/LiveStreams/Close').map((one) => one.query.get('liveStreamId')).sort()

/** What the server says once someone is in a group, and whenever its list changes. */
const joined = () => sync.handle({ type: 'SyncPlayGroupUpdate', data: { Type: 'GroupJoined', Data: { GroupId: 'group', GroupName: 'Group', Participants: ['Ada', 'Leo'] } } } as never)
const group = (Reason: string, ids: string[], at = 0, more = {}) => sync.handle({ type: 'SyncPlayGroupUpdate', data: { Type: 'PlayQueue', Data: { Reason, Playlist: ids.map((id) => ({ ItemId: id, PlaylistItemId: `entry-${id}` })), PlayingItemIndex: at, StartPositionTicks: 0, RepeatMode: 'RepeatNone', ShuffleMode: 'Sorted', ...more } } } as never)
/** Lets time pass at once, as far as the clock goes. */
let ahead = 0
const clock = Date.now
Date.now = () => clock() + ahead
/** Waits for something, however busy this computer is. */
const asks = (id: string) => sentTo(`/Items/${id}/PlaybackInfo`)
after(() => { playback.stop(); sync.reset() })
beforeEach(async () => {
  playback.stop()
  sync.reset()
  await wait()
  streams = 0
  slowness = 0
  late = []
  video.isRefusing = false
  change({ playNext: true, stillWatchingAfter: 0, cinemaMode: false, segmentActions: { Intro: 'ask', Outro: 'ask' } })
  playback.message.value = null
  accounts.add({ User: { Id: 'ada', Name: 'Ada' }, AccessToken: 'token-a' } as never)
})

test('a channel is let go exactly once, whenever someone leaves', async () => {
  server([channel('one'), channel('two')])
  // After the picture came: the report about stopping does it, and closing it as well would take someone else's away.
  playback.playList([channel('one')])
  await wait(20)
  video.arrives(Infinity)
  playback.stop()
  await wait(20)
  assert.deepEqual([sentTo('/Sessions/Playing/Stopped').map((one) => one.body.LiveStreamId), closed()], [['stream1'], []])
  // Before the picture came, but after the server opened it.
  playback.playList([channel('one')])
  await wait(20)
  playback.stop()
  await wait(20)
  assert.deepEqual([sentTo('/Sessions/Playing/Stopped').length, closed()], [1, ['stream2']])
  // While the server was still opening it.
  slowness = 30
  playback.playList([channel('one')])
  await wait()
  playback.stop()
  await wait(60)
  assert.deepEqual([sentTo('/Sessions/Playing/Stopped').length, closed()], [1, ['stream2', 'stream3']])
})
test('going through the channels quickly leaves only the last one open', async () => {
  server([channel('one'), channel('two'), channel('three')])
  playback.playList([channel('one'), channel('two'), channel('three')])
  await wait(20)
  video.arrives(Infinity)
  slowness = 20
  playback.next()
  await wait()
  playback.next()
  await wait(80)
  assert.equal(playback.entry.value?.item.Id, 'three')
  assert.equal(sentTo('/Sessions/Playing/Stopped')[0].body.LiveStreamId, 'stream1')
  assert.equal(closed().length, 1)
  assert.notEqual(closed()[0], playback.source.value?.LiveStreamId)
})
test("what was on before can't spoil the next one", async () => {
  server([channel('one'), channel('two')])
  playback.playList([channel('one'), channel('two')])
  await wait(20)
  video.arrives(Infinity)
  slowness = 20
  playback.next()
  await wait()
  engine.on.failed('gone')
  await wait(50)
  const [last] = asked.filter((one) => one.path.endsWith('/two/PlaybackInfo'))
  assert.equal(asked.filter((one) => one.path.endsWith('/two/PlaybackInfo')).length, 1)
  assert.equal(last.body.EnableDirectStream, true)
})
test('another quality of a channel goes by the one that is already open', async () => {
  server([channel('one')])
  playback.playList([channel('one')])
  await wait(20)
  video.arrives(Infinity)
  playback.setBitrate(3_000_000)
  await wait(20)
  video.arrives(Infinity)
  assert.equal(streams, 1)
  assert.deepEqual(closed(), [])
  playback.stop()
  await wait(20)
  assert.deepEqual([sentTo('/Sessions/Playing/Stopped').map((one) => one.body.LiveStreamId), closed()], [['stream1'], []])
})
test('a show with nothing to play leaves the page as it was, with a message', async () => {
  for (const answer of [{ Items: [] }, new Response(null, { status: 502 })]) {
    server([], ({ path }) => (path.includes('/Shows/') || path.endsWith('/Items') ? answer instanceof Response ? answer.clone() : answer : undefined))
    const playing = playback.play({ Id: 'show', Type: 'Series', Name: 'Show', IsFolder: true } as Item)
    assert.equal(playback.showsPlayer.value, true)
    await playing
    assert.deepEqual([playback.showsPlayer.value, playback.isPreparing.value, playback.item.value], [false, false, null])
    assert.ok(playback.message.value)
    playback.message.value = null
  }
})
test("a step ahead before it's open doesn't become the new place", async () => {
  const resumed = film('one', { UserData: { PlaybackPositionTicks: 150 * TICKS } as Item['UserData'] })
  server([resumed])
  change({ resumeRewind: 0 })
  slowness = 20
  playback.playList([resumed])
  await wait()
  playback.skip(30)
  await wait(50)
  video.arrives()
  assert.equal(playback.now(), 150)
  playback.skip(30)
  assert.equal(playback.now(), 180)
})
test('where it stopped is told in the name of whoever watched it', async () => {
  server([film('one')])
  playback.playList([film('one')])
  await wait(20)
  video.arrives()
  video.currentTime = 200
  accounts.add({ User: { Id: 'leo', Name: 'Leo' }, AccessToken: 'token-l' } as never)
  playback.leave()
  await wait(20)
  const [stopped] = sentTo('/Sessions/Playing/Stopped')
  assert.match(stopped.headers.Authorization, /token-a/)
})
test('credits that are skipped by themselves are an end like any other', async () => {
  const episode = (Id: string) => film(Id, { Type: 'Episode' }), all = [episode('one'), episode('two')]
  const segments = { Items: [{ Id: 'credits', Type: 'Outro', StartTicks: 500 * TICKS, EndTicks: 600 * TICKS }] }
  const start = async () => { server(all, ({ path }) => (path.startsWith('/MediaSegments') ? segments : undefined)); playback.playList(all); await wait(20); video.arrives(); await wait(300); video.currentTime = 510; await wait(300) }
  change({ segmentActions: { Outro: 'skip' }, playNext: false })
  await start()
  assert.equal(playback.isActive.value, false, 'the next one began although nothing should')
  assert.equal(sentTo('/Sessions/Playing/Stopped')[0].body.PositionTicks, 600 * TICKS)
  change({ playNext: true, stillWatchingAfter: 1 })
  await start()
  assert.equal(playback.asksStillWatching.value, true)
  change({ stillWatchingAfter: 0 })
  await start()
  assert.equal(playback.entry.value?.item.Id, 'two')
})
const command = (Command: string, position: number, more = {}) => sync.handle({ type: 'SyncPlayCommand', data: { GroupId: 'group', PlaylistItemId: 'entry-one', Command, PositionTicks: position * TICKS, ...more } })
const utc = (time: number) => new Date(time).toISOString()
async function together(serverNow = clock) {
  server([film('one')], (one) => {
    if (one.path !== '/GetUtcTime') return
    const time = utc(serverNow())
    return { RequestReceptionTime: time, ResponseTransmissionTime: time }
  })
  joined()
  group('NewPlaylist', ['one'])
  await until(() => video.src && sentTo('/SyncPlay/Ping').length)
  video.arrives()
  video.tell('canplay')
  await until(() => sentTo('/SyncPlay/Ready').length)
}

test('a late start catches up on server time despite a wall clock change, and an older command cannot undo it', async (t) => {
  const now = clock()
  t.mock.method(performance, 'now', () => 4000)
  await together(() => now)
  ahead += 90_000
  try {
    command('Unpause', 20, { When: utc(now - 1200), EmittedAt: utc(now) })
    assert.ok(!video.paused && Math.abs(video.currentTime - 21.2) < 0.001)
    command('Pause', 10, { EmittedAt: utc(now - 100) })
    command('Pause', 12, { GroupId: 'old' })
    command('Pause', 13, { PlaylistItemId: 'old', EmittedAt: utc(now + 2000) })
    assert.equal(video.paused, false)
    command('Pause', 21.25, { EmittedAt: utc(now + 1) })
    assert.equal(video.paused, true)
    assert.ok(Math.abs(video.currentTime - 21.25) <= 0.025)
  } finally { ahead -= 90_000 }
})
test('an untagged command while away belongs to the group’s current video until it changes', async () => {
  server([film('one'), film('two')])
  joined()
  group('NewPlaylist', ['one', 'two'], 1)
  async function ready(count: number) {
    await until(() => video.src && playback.entry.value)
    video.arrives()
    video.tell('canplay')
    await until(() => sentTo('/SyncPlay/Ready').length === count)
    return sentTo('/SyncPlay/Ready')[count - 1].body
  }
  await ready(1)
  playback.stop()
  command('Pause', 12, { PlaylistItemId: undefined, EmittedAt: utc(1000) })
  command('Pause', 7, { PlaylistItemId: 'entry-one' })
  group('Queue', ['one', 'two'], 1)
  await sync.rejoin()
  const back = await ready(2)
  assert.equal(back.PlaylistItemId, 'entry-two')
  assert.equal(back.PositionTicks, 12 * TICKS)
  playback.stop()
  group('NextItem', ['one'], 0, { Playlist: [{ ItemId: 'one', PlaylistItemId: 'entry-two' }], StartPositionTicks: 3 * TICKS, LastUpdate: utc(2000) })
  command('Pause', 12, { PlaylistItemId: undefined, EmittedAt: utc(1000) })
  command('Pause', 9, { PlaylistItemId: 'entry-two', EmittedAt: utc(1000) })
  await sync.rejoin()
  const next = await ready(3)
  assert.equal(playback.entry.value?.item.Id, 'one')
  assert.equal(next.PlaylistItemId, 'entry-two')
  assert.equal(next.PositionTicks, 3 * TICKS)
  // A Stop from the previous film can arrive before the first command for this one.
  command('Stop', 0, { PlaylistItemId: undefined, EmittedAt: utc(1000) })
  assert.equal(playback.isActive.value, true)
  command('Stop', 0, { PlaylistItemId: undefined, EmittedAt: utc(3000) })
  assert.equal(playback.isActive.value, false)
})
test('returning waits for the server and catches up after the queue moves around the same video', async (t) => {
  let now = 1000, release!: () => void
  t.mock.method(performance, 'now', () => now)
  server([film('one'), film('two')], ({ path, body }) => {
    if (path === '/SyncPlay/SetIgnoreWait' && !body.IgnoreWait) return new Promise((resolve) => { release = () => resolve({}) })
  })
  joined()
  group('NewPlaylist', ['one'])
  await until(() => video.src)
  video.arrives()
  video.tell('canplay')
  await until(() => sentTo('/SyncPlay/Ready').length)
  playback.stop()
  command('Unpause', 20, { When: utc(2000), EmittedAt: utc(2000) })
  const back = sync.rejoin()
  await until(() => release)
  group('Queue', ['two', 'one'], 1)
  await wait()
  assert.equal(asks('one').length, 1)
  now += 5000
  release()
  await back
  video.arrives()
  video.tell('canplay')
  await until(() => sentTo('/SyncPlay/Ready').length === 2)
  const ready = sentTo('/SyncPlay/Ready')[1].body
  assert.deepEqual([ready.PlaylistItemId, ready.PositionTicks, playback.index.value], ['entry-one', 25 * TICKS, 1])
  assert.equal(asks('one').length, 2)
})
test('a replacement and seek during a delayed return open just the latest list, after the reply', async () => {
  let release!: () => void
  server([film('one'), film('two')], ({ path, body }) => {
    if (path === '/SyncPlay/SetIgnoreWait' && !body.IgnoreWait) return new Promise((resolve) => { release = () => resolve({}) })
  })
  joined()
  group('NewPlaylist', ['one'])
  playback.stop()
  const back = sync.rejoin()
  await until(() => release)
  group('NewPlaylist', ['two'])
  command('Seek', 37, { PlaylistItemId: 'entry-two' })
  group('Queue', ['one', 'two'], 1)
  await wait()
  assert.deepEqual([asks('one').length, asks('two').length], [0, 0])
  release()
  await back
  video.arrives()
  video.tell('canplay')
  await until(() => sentTo('/SyncPlay/Ready').length)
  assert.deepEqual(sentTo('/SyncPlay/Ready').map(({ body }) => [body.PlaylistItemId, body.PositionTicks]), [['entry-two', 37 * TICKS]])
  assert.deepEqual([asks('one').length, asks('two').length, playback.index.value], [0, 1, 1])
})
test('a scheduled start can be cancelled by the pause button or by closing the video', async (t) => {
  let now = 2000
  const time = clock()
  t.mock.method(performance, 'now', () => now)
  await together(() => time + now - 2000)
  playback.toggle()
  assert.equal(playback.offersPlay.value, false)
  command('Unpause', 0, { When: utc(time + 100) })
  assert.equal(video.paused, true)
  playback.toggle()
  assert.equal(sentTo('/SyncPlay/Pause').length, 1)
  now += 150
  await wait(150)
  assert.equal(video.paused, true)
  command('Unpause', 0, { When: utc(time + 250) })
  playback.stop()
  now += 150
  await wait(150)
  assert.equal(sync.isStarting.value, false)
  assert.equal(video.paused, true)
})
test('a timer that wakes up late starts at the position the group has reached by then', async (t) => {
  const time = clock()
  let now = 2000
  t.mock.method(performance, 'now', () => now)
  await together(() => time + now - 2000)
  command('Unpause', 5, { When: utc(time + 60) })
  assert.equal(video.paused, true)
  now += 610
  await until(() => !video.paused)
  assert.ok(Math.abs(video.currentTime - 5.55) < 0.001)
})
test('the new scene opens locally before the server answers and no old clock moves it back', async () => {
  await together()
  command('Unpause', 0, { When: utc(clock()) })
  playback.seek(32)
  assert.equal(video.currentTime, 32)
  await wait(270)
  assert.equal(video.currentTime, 32)
  video.seeking = true
  video.tell('seeking')
  command('Seek', 32)
  assert.equal(sentTo('/SyncPlay/Ready').length, 1)
  video.seeking = false
  video.tell('seeked')
  assert.equal(sentTo('/SyncPlay/Ready').length, 2)
  assert.equal(sentTo('/SyncPlay/Ready')[1].body.PositionTicks, 32 * TICKS)
  command('Seek', 32, { EmittedAt: utc(clock()) })
  assert.equal(sentTo('/SyncPlay/Ready').length, 3)
})
test('a seek received while opening the file supersedes the original start', async () => {
  server([film('one')])
  joined()
  group('NewPlaylist', ['one'])
  command('Seek', 30)
  await until(() => video.src)
  video.arrives()
  video.tell('canplay')
  await until(() => sentTo('/SyncPlay/Ready').length)
  assert.deepEqual(sentTo('/SyncPlay/Ready').map((one) => one.body.PositionTicks), [30 * TICKS])
})
for (const action of ['Seek', 'Unpause']) test(`editing the queue during lookup keeps a pending ${action} for the same entry`, async () => {
  let release!: () => void
  server([film('one'), film('two')], ({ query }) => {
    if (query.get('ids') === 'one') return new Promise((resolve) => { release = () => resolve({ Items: [film('one')] }) })
  })
  joined()
  group('NewPlaylist', ['one'])
  await until(() => release)
  command(action, 35)
  group('Queue', ['two', 'one'], 1)
  command(action, 35) // An identical retransmission can't rescue a cancelled command.
  await until(() => video.src)
  release()
  video.arrives()
  video.tell('canplay')
  await until(() => sentTo('/SyncPlay/Ready').length || !video.paused)
  assert.deepEqual([playback.queue.value.map((one) => one.item.Id), playback.index.value], [['two', 'one'], 1])
  assert.deepEqual([video.currentTime, video.paused, asks('one').length, asks('two').length], [35, action === 'Seek', 1, 0])
  assert.deepEqual(sentTo('/SyncPlay/Ready').map(({ body }) => [body.PlaylistItemId, body.PositionTicks]), action === 'Seek' ? [['entry-one', 35 * TICKS]] : [])
})
test('Next and Previous during lookup act on the new group entry', async () => {
  server([film('one'), film('two'), film('three')])
  joined()
  group('NewPlaylist', ['one'])
  await until(() => video.src)
  group('NextItem', ['one', 'two', 'three'], 1)
  playback.next()
  playback.previous()
  for (const action of ['NextItem', 'PreviousItem']) {
    assert.deepEqual(sentTo(`/SyncPlay/${action}`).map(({ body }) => body.PlaylistItemId), ['entry-two'])
  }
})
test('the old video ending while a new one is being looked up cannot skip the new one', async () => {
  server([film('one'), film('two')])
  joined()
  group('NewPlaylist', ['one'])
  await until(() => video.src)
  video.arrives()
  video.tell('canplay')
  await until(() => sentTo('/SyncPlay/Ready').length)
  command('Unpause', 599)
  video.tell('seeked')
  const first = video.src
  group('NextItem', ['two'])
  video.tell('ended')
  await until(() => video.src && video.src !== first)
  video.arrives()
  video.tell('canplay')
  await until(() => sentTo('/SyncPlay/Ready').length === 2)
  assert.equal(sentTo('/SyncPlay/NextItem').length, 0)
  command('Unpause', 599, { PlaylistItemId: 'entry-two' })
  video.tell('seeked')
  video.tell('ended')
  assert.deepEqual(sentTo('/SyncPlay/NextItem').map(({ body }) => body.PlaylistItemId), ['entry-two'])
})
test('only sustained drift on moving frames changes speed, and stopping restores normal speed', async (t) => {
  let now = 1000
  const time = clock()
  t.mock.method(performance, 'now', () => now)
  let check!: () => void
  const interval = globalThis.setInterval
  t.mock.method(globalThis, 'setInterval', (callback: () => void, ms: number) => {
    if (ms === 200) { check = callback; return 0 }
    return interval(callback, ms)
  })
  await together(() => time + now - 1000)
  command('Unpause', 8, { When: utc(time) })
  function frame(error: number) {
    now += 200
    video.currentTime = 8 + (now - 1000) / 1000 - error
    check()
  }
  for (let i = 0; i < 8; i++) { now += 200; check() }
  assert.equal(video.currentTime, 8)
  assert.equal(video.playbackRate, 1)
  for (const error of [0, 0, 0.25, 0, 0]) frame(error)
  assert.equal(video.playbackRate, 1)
  for (const error of [0.1, 0.1, 0.1]) frame(error)
  assert.equal(video.playbackRate, 1.01)
  for (const error of [-0.1, -0.1, -0.1]) frame(error)
  assert.equal(video.playbackRate, 0.99)
  frame(0); frame(0)
  assert.equal(video.playbackRate, 1)
  for (let i = 0; i < 4; i++) frame(1)
  assert.equal(video.currentTime, 8 + (now - 1000) / 1000)
  for (let i = 0; i < 5; i++) frame(0.1)
  assert.equal(video.playbackRate, 1.01)
  command('Pause', 8)
  assert.equal(video.playbackRate, 1)
})
test('a seek with only a single frame waits for more data before reporting ready', async () => {
  await together()
  video.readyState = 2
  command('Seek', 8)
  assert.equal(sentTo('/SyncPlay/Ready').length, 1)
  video.readyState = 3
  video.tell('canplay')
  await until(() => sentTo('/SyncPlay/Ready').length === 2)
  assert.equal(sentTo('/SyncPlay/Ready')[1].body.PositionTicks, 8 * TICKS)
})
test('a buffering report reaches the server before recovery and the stopped clock is left behind', async (t) => {
  let now = 1000
  const time = clock(), origin = now
  t.mock.method(performance, 'now', () => now)
  await together(() => time + now - origin)
  command('Unpause', 12, { When: utc(time) })
  let release!: () => void
  const original = globalThis.fetch
  t.mock.method(globalThis, 'fetch', async (...args: Parameters<typeof fetch>) => {
    const response = original(...args)
    if (String(args[0]).endsWith('/Buffering')) await new Promise<void>((resolve) => { release = resolve })
    return response
  })
  video.tell('waiting')
  now += 850
  await until(() => sentTo('/SyncPlay/Buffering').length)
  video.tell('playing')
  await wait()
  assert.equal(sentTo('/SyncPlay/Ready').length, 1)
  release()
  await until(() => sentTo('/SyncPlay/Ready').length === 2)
  await wait(250)
  assert.equal(video.currentTime, 12)
  now += 1000
  await wait(250)
  assert.equal(video.currentTime, 12)
  for (let i = 0; i < 6 && video.currentTime < 13.2; i++) {
    now += 200
    video.currentTime += 0.2
    await wait(205)
  }
  assert.ok(video.currentTime > 12 + (now - origin - 850) / 1000 - 0.3)
})
test('a stale clock reply after leaving never reaches the next group', async () => {
  let answer!: (result: unknown) => void
  server([], (one) => {
    if (one.path === '/GetUtcTime') return new Promise((resolve) => { answer = resolve })
  })
  joined()
  const first = answer
  sync.reset()
  joined()
  const time = utc(clock())
  first({ RequestReceptionTime: time, ResponseTransmissionTime: time })
  await wait()
  assert.equal(sentTo('/SyncPlay/Ping').length, 0)
  answer({ RequestReceptionTime: time, ResponseTransmissionTime: time })
  await until(() => sentTo('/SyncPlay/Ping').length === 1)
})
test('in a group, the press on Play starts it right away where a browser insists on a touch', async () => {
  server([film('one')])
  joined()
  group('NewPlaylist', ['one'])
  await wait(20)
  video.arrives()
  video.isRefusing = true
  playback.applyPlay()
  await wait()
  assert.equal(playback.isBlocked.value, true)
  video.isRefusing = false
  playback.resume()
  assert.equal(video.paused, false)
  assert.equal(sentTo('/SyncPlay/Unpause').length, 1)
})
test('changes to the list of a group go to everyone', async () => {
  server(['one', 'two', 'three', 'four'].map((id) => film(id)))
  joined()
  group('NewPlaylist', ['one', 'two', 'three'], 1)
  await wait(20)
  video.arrives()
  const keys = playback.queue.value.map((one) => one.key), names = () => playback.queue.value.map((one) => one.item.Id)
  playback.playNext([film('four')])
  playback.addToQueue([film('four')])
  playback.move(2, 0)
  playback.remove(keys[0])
  playback.remove(keys[1])
  playback.clearUpcoming()
  playback.setRepeat('RepeatAll')
  playback.toggleShuffle()
  await wait()
  assert.deepEqual([...sentTo('/SyncPlay/Queue'), ...sentTo('/SyncPlay/MovePlaylistItem'), ...sentTo('/SyncPlay/RemoveFromPlaylist'), ...sentTo('/SyncPlay/SetRepeatMode'), ...sentTo('/SyncPlay/SetShuffleMode')].map((one) => one.body), [
    { ItemIds: ['four'], Mode: 'QueueNext' }, { ItemIds: ['four'], Mode: 'Queue' }, { PlaylistItemId: 'entry-three', NewIndex: 0 },
    { PlaylistItemIds: ['entry-one'], ClearPlaylist: false, ClearPlayingItem: false }, { PlaylistItemIds: ['entry-three'], ClearPlaylist: false, ClearPlayingItem: false }, { Mode: 'RepeatAll' }, { Mode: 'Shuffle' },
  ])
  // Nothing changes here before the server says so, or the places in the two lists would be different ones.
  assert.deepEqual(names(), ['one', 'two', 'three'])
  const asks = sentTo('/Items/two/PlaybackInfo').length
  group('QueueNext', ['one', 'two', 'four', 'three'], 1, { RepeatMode: 'RepeatAll', ShuffleMode: 'Shuffle' })
  await wait(20)
  assert.deepEqual([names(), playback.index.value, playback.repeat.value, playback.isShuffled.value], [['one', 'two', 'four', 'three'], 1, 'RepeatAll', true])
  assert.deepEqual([0, 1, 3].map((at) => playback.queue.value[at].key), keys, 'what was there before is made anew')
  assert.equal(sentTo('/Items/two/PlaybackInfo').length, asks, 'what plays was opened again')
  playback.jump(playback.queue.value[2].key)
  await wait()
  assert.deepEqual(sentTo('/SyncPlay/SetPlaylistItem').map((one) => one.body), [{ PlaylistItemId: 'entry-four' }])
})
test('a group that moves on twice quickly ends up on the last one', async () => {
  server(['one', 'two', 'three'].map((id) => film(id)))
  joined()
  late = [['ids=one', 60], ['ids=two', 10]]
  group('NewPlaylist', ['one'])
  await wait(5)
  group('NewPlaylist', ['two'])
  await wait(120)
  video.arrives()
  video.tell('canplay')
  for (let i = 0; i < 100 && !sentTo('/SyncPlay/Ready').length; i++) await wait(10)
  assert.equal(playback.entry.value?.item.Id, 'two')
  assert.equal(sentTo('/Items/one/PlaybackInfo').length, 0)
  assert.deepEqual(sentTo('/SyncPlay/Ready').map((one) => one.body.PlaylistItemId), ['entry-two'])
})
test('a longer list that comes in before the first one is open still opens what the group is on', async () => {
  server(['one', 'two', 'three'].map((id) => film(id)))
  playback.play(film('three'))
  await wait(20)
  video.arrives()
  joined()
  late = [['ids=one', 30]]
  group('NewPlaylist', ['one'])
  await wait(5)
  group('Queue', ['one', 'two'])
  await wait(80)
  video.arrives()
  video.tell('canplay')
  for (let i = 0; i < 100 && !sentTo('/SyncPlay/Ready').length; i++) await wait(10)
  await wait(120)
  assert.deepEqual([playback.queue.value.map((one) => one.item.Id), playback.item.value?.Id], [['one', 'two'], 'one'])
  assert.equal(sentTo('/Items/one/PlaybackInfo').length, 1)
  assert.equal(sentTo('/SyncPlay/Ready').length, 1)
})
test("a video that was closed before it was found doesn't come back", async () => {
  server([film('one'), film('two')])
  joined()
  group('NewPlaylist', ['one'])
  await wait(20)
  video.arrives()
  late = [['ids=two', 30]]
  group('NewPlaylist', ['two'])
  await wait(5)
  playback.stop()
  await wait(60)
  assert.equal(playback.isActive.value, false)
  assert.equal(sync.canRejoin.value, true)
})
test('the server hears where a film stopped when a group moves on', async () => {
  server([film('one'), film('two')])
  joined()
  group('NewPlaylist', ['one', 'two'])
  await wait(20)
  video.arrives()
  playback.applyPlay()
  video.currentTime = 90
  video.tell('timeupdate')
  await wait(300)
  group('NextItem', ['one', 'two'], 1)
  await wait(20)
  video.arrives()
  playback.applyPlay()
  await wait(20)
  assert.deepEqual(sentTo('/Sessions/Playing/Stopped').map((one) => [one.body.ItemId, one.body.PositionTicks]), [['one', 90 * TICKS]])
  assert.deepEqual(sentTo('/Sessions/Playing').map((one) => one.body.ItemId), ['one', 'two'])
  assert.ok(sentTo('/Sessions/Playing/Progress').every((one) => one.body?.ItemId), 'a report without anything in it')
})
test('music goes on by itself in a group that has nothing on yet', async () => {
  server(['one', 'two'].map((Id) => ({ ...film(Id), Type: 'Audio' }) as Item))
  playback.playList(['one', 'two'].map((Id) => ({ ...film(Id), Type: 'Audio' }) as Item))
  await wait(20)
  const audio = engine.audio as unknown as Media
  audio.arrives()
  joined()
  // The server says this to everyone who joins a group that has nothing on.
  sync.handle({ type: 'SyncPlayCommand', data: { Command: 'Stop' } } as never)
  await wait(20)
  assert.equal(playback.isActive.value, true)
  playback.pause()
  assert.equal(audio.paused, true)
  playback.resume()
  assert.equal(audio.paused, false)
  playback.next()
  await wait(20)
  assert.equal(playback.entry.value?.item.Id, 'two')
  assert.equal(asked.filter((one) => /SyncPlay\/(Pause|Unpause|NextItem)/.test(one.path)).length, 0)
})
test('Play tries again after the server was away', async () => {
  const songs = ['one', 'two'].map((Id) => ({ ...film(Id), Type: 'Audio' }) as Item)
  let isAway = false
  server(songs, () => (isAway ? new Response(null, { status: 502 }) : undefined))
  playback.playList(songs)
  await wait(20)
  ;(engine.audio as unknown as Media).arrives()
  isAway = true
  playback.next()
  await wait(20)
  assert.ok(playback.error.value)
  isAway = false
  playback.toggle()
  await wait(20)
  assert.deepEqual([playback.error.value, playback.source.value?.Id], [null, 'two'])
})
test('a recording that is still being made can be moved through', async () => {
  const one = film('one', { Type: 'Recording', RunTimeTicks: undefined })
  server([one], ({ path }) => (path.endsWith('/PlaybackInfo') ? { MediaSources: [{ Id: 'one', IsInfiniteStream: true, Container: 'mp4', SupportsDirectPlay: true, MediaStreams: [] }] } : undefined))
  playback.playList([one])
  await wait(20)
  video.arrives(90)
  await wait(300)
  assert.deepEqual([playback.isLive.value, playback.duration.value], [false, 90])
  playback.seek(60)
  assert.equal(playback.now(), 60)
  video.duration = 120
  await wait(300)
  assert.equal(playback.duration.value, 120)
  // It's made from the beginning again, and goes on where it was as soon as that's there.
  playback.setBitrate(3_000_000)
  await wait(20)
  video.arrives(20)
  video.currentTime = 1
  await wait(300)
  assert.equal(playback.now(), 1)
  video.duration = 80
  await wait(300)
  assert.equal(playback.now(), 60)
})
test('streams keep their place when a file is added in front of them', () => {
  const external = (Path: string, Index: number) => ({ Type: 'Subtitle', IsExternal: true, Path, Index }), inside = (Type: string, Index: number) => ({ Type, Index })
  const old = [external('/en.srt', 0), inside('Video', 1), inside('Audio', 2), inside('Audio', 3), inside('Subtitle', 4)] as never[]
  const fresh = [external('/da.srt', 0), external('/en.srt', 1), inside('Video', 2), inside('Audio', 3), inside('Audio', 4), inside('Subtitle', 5)] as never[]
  assert.deepEqual([0, 2, 3, 4, null, 9].map((at) => movedTo(at, old, fresh)), [1, 3, 4, 5, null, null])
})
test('quiet songs get louder only as far as there is room', () => {
  assert.equal(loudness(100, 0), 1)
  assert.equal(loudness(100, 6), 1)
  assert.ok(loudness(50, 6) > loudness(50, 0) * 1.9)
  assert.ok(loudness(100, -6) < 0.52)
  assert.equal(loudness(50, 30), loudness(50, 12))
  assert.equal(loudness(0, 12), 0)
})
test('something that is opened again after a while has all the time it needs', async () => {
  server([film('one')])
  playback.play(film('one'))
  await until(() => asks('one').length)
  await wait(20)
  video.arrives()
  await until(() => playback.hasStarted.value)
  playback.setRepeat('RepeatOne')
  ahead += 80_000
  slowness = 600
  video.currentTime = 599
  await wait(300)
  video.ended = true
  video.tell('ended')
  await wait(500)
  assert.equal(playback.isPreparing.value, true)
  await until(() => asks('one').length === 2)
  slowness = 0
  await wait(300)
  assert.deepEqual(asks('one').map((one) => [one.body.EnableDirectPlay, one.body.StartTimeTicks]), [[true, 0], [true, 0]])
  video.ended = false
})
test('a show that takes a while to find plays, whatever was on before', async () => {
  const episode = film('first', { Type: 'Episode', SeriesId: 'show', ParentIndexNumber: 1, IndexNumber: 1 })
  server([film('one'), episode], ({ path }) => (path.startsWith('/Shows/') ? { Items: path.endsWith('/Episodes') ? [episode] : [] } : undefined))
  playback.play(film('one'))
  await until(() => asks('one').length)
  await wait(20)
  video.arrives()
  ahead += 80_000
  late = [['/Episodes', 600]]
  playback.play({ Id: 'show', Type: 'Series', Name: 'Show', IsFolder: true } as Item)
  await until(() => asks('first').length)
  assert.equal(asks('one').length, 1, 'what was on before was opened again')
  assert.equal(playback.entry.value?.item.Id, 'first')
})
test('Repeat is over once something is closed, or something else than music begins', async () => {
  const song = (Id: string) => ({ ...film(Id), Type: 'Audio' }) as Item
  server([film('one'), film('two'), song('three'), song('four')])
  playback.playList([film('one')])
  playback.setRepeat('RepeatOne')
  playback.stop()
  assert.equal(playback.repeat.value, 'RepeatNone')
  playback.playList([song('three')])
  playback.setRepeat('RepeatAll')
  playback.playList([song('four')])
  await wait(20)
  assert.equal(playback.repeat.value, 'RepeatAll')
  playback.playList([film('two')])
  await wait(20)
  assert.equal(playback.repeat.value, 'RepeatNone')
  // A book is only sound too, but it has an end, and no button for this.
  playback.playList([song('three')])
  playback.setRepeat('RepeatOne')
  playback.playList([{ ...film('one'), Type: 'AudioBook' }])
  await wait(20)
  assert.equal(playback.repeat.value, 'RepeatNone')
})
/** Opens something and stops it again after a moment. */
const pauseAt = async (one: Item, length: number, place: number) => {
  playback.playList([one])
  await until(() => asks(one.Id).length)
  await wait(20)
  const media = engine.element as unknown as Media
  media.arrives(length)
  await until(() => sentTo('/Sessions/Playing').length)
  media.currentTime = place
  await wait(300)
  playback.pause()
  await wait(300)
}
const progress = () => sentTo('/Sessions/Playing/Progress').length
test("the server still hears about a channel that's paused, or it would close it", async () => {
  server([channel('one')])
  await pauseAt(channel('one'), Infinity, 100)
  const before = progress()
  await wait(300)
  assert.equal(progress(), before)
  ahead += 61_000
  await until(() => progress() > before)
  assert.equal(sentTo('/Sessions/Playing/Progress').at(-1)!.body.IsPaused, true)
})
test("paused music can still be started from another device, and a book's place is left alone", async () => {
  const song = { ...film('one'), Type: 'Audio' } as Item, book = { ...film('two'), Type: 'AudioBook' } as Item
  server([song, book])
  for (const [one, isHeard] of [[song, true], [book, false]] as const) {
    asked.length = 0
    await pauseAt(one, 600, 100)
    const before = progress()
    for (let i = 0; i < 3; i++) { ahead += 150_000; await wait(280) }
    assert.equal(progress() > before + 2, isHeard, one.Type)
    playback.stop()
  }
})
test("a paused film that has to be opened again stays paused, and doesn't bring back its old place either", async () => {
  server([film('one')])
  await pauseAt(film('one'), 600, 100)
  // The computer slept, and its connection broke.
  ahead += 8 * 3_600_000
  engine.on.failed('gone', true)
  await until(() => asks('one').length === 2)
  await wait(20)
  video.arrives()
  await wait(300)
  assert.deepEqual([video.paused, playback.isPaused.value, playback.now(), sentTo('/Sessions/Playing').length], [true, true, 100, 1])
  playback.resume()
  video.tell('playing')
  await wait(20)
  assert.deepEqual([video.paused, sentTo('/Sessions/Playing').map((one) => one.body.PositionTicks / TICKS)], [false, [0, 100]])
  // Someone who only just paused it is still here, and the server hears about what's open now.
  video.currentTime = 200
  await wait(300)
  playback.pause()
  await wait(20)
  engine.on.failed('gone', true)
  await until(() => asks('one').length === 3)
  await wait(20)
  video.arrives()
  await wait(20)
  assert.deepEqual([video.paused, sentTo('/Sessions/Playing').map((one) => one.body.PositionTicks / TICKS)], [true, [0, 100, 200]])
})
test("the server sends what neither Bloom nor the browser can play from the file, though it's told that it plays", async () => {
  const streams = (Codec: string) => [{ Index: 0, Type: 'Video', Codec: 'vp9' }, { Index: 1, Type: 'Audio', Codec, Language: 'ita' }, { Index: 2, Type: 'Audio', Codec: 'aac', Language: 'eng' }]
  const answers = (more: object) => server([film('one')], (one) => (one.path.endsWith('/PlaybackInfo') ? { PlaySessionId: 's', MediaSources: [{ Id: 'one', Container: 'mp4', SupportsDirectPlay: one.body.EnableDirectPlay, TranscodingUrl: '/videos/one/master.m3u8', DefaultAudioStreamIndex: 1, MediaStreams: streams('aac'), ...more }] } : undefined))
  const open = async () => { playback.playList([film('one')]); await wait(20); return [asks('one').map((one) => [one.body.EnableDirectPlay, one.body.AudioStreamIndex]), playback.method.value] }
  answers({})
  assert.deepEqual(await open(), [[[true, undefined]], 'DirectPlay'])
  // The browser would go on with the first sound.
  video.arrives()
  playback.selectAudio(2)
  await wait(20)
  assert.deepEqual(asks('one').slice(1).map((one) => [one.body.EnableDirectPlay, one.body.AudioStreamIndex]), [[true, 2], [false, 2]])
  assert.equal(playback.method.value, 'DirectStream')
  playback.stop()
  // A film from somewhere else on the web, which can't be read in parts.
  answers({ Container: 'mkv', Protocol: 'Http', MediaStreams: streams('dts') })
  assert.deepEqual(await open(), [[[true, undefined], [false, 1]], 'DirectStream'])
})
test('the server only draws the subtitles that nobody draws here, and not while the film plays from its file', async () => {
  const streams = [{ Index: 0, Type: 'Video', Codec: 'h264' }, { Index: 1, Type: 'Audio', Codec: 'aac' }, { Index: 2, Type: 'Subtitle', Codec: 'dvdsub' }, { Index: 3, Type: 'Subtitle', Codec: 'xsub' }]
  let isRefused = true
  server([film('one')], (one) => (one.path.endsWith('/PlaybackInfo') ? { PlaySessionId: 's', MediaSources: [{ Id: 'one', Container: 'mkv', SupportsDirectPlay: one.body.EnableDirectPlay && !isRefused, TranscodingUrl: `/videos/one/master.m3u8${one.body.SubtitleStreamIndex < 0 ? '' : '?TranscodeReasons=SubtitleCodecNotSupported'}`, MediaStreams: streams }] } : undefined))
  const said = () => asks('one').map(({ body }) => [body.EnableDirectPlay, body.SubtitleStreamIndex, !!body.AlwaysBurnInSubtitleWhenTranscoding, body.DeviceProfile.SubtitleProfiles.length > 0])
  playback.playList([film('one')])
  await wait(20)
  video.arrives()
  // Bloom draws these itself, also over what the server sends.
  playback.selectSubtitle(2)
  await wait(20)
  playback.reload()
  await wait(20)
  assert.deepEqual(said(), [[true, -1, false, true], [true, -1, false, true]])
  asked.length = 0
  // Nobody here can draw these.
  video.arrives()
  playback.selectSubtitle(3)
  await wait(20)
  assert.deepEqual(said().at(-1), [false, 3, true, false])
  asked.length = 0
  // And these couldn't be read after all. The server could send the file as it is, but then they'd be missing.
  isRefused = false
  video.arrives()
  playback.selectSubtitle(2)
  await wait(20)
  video.arrives()
  playback.burnSubtitle()
  await wait(20)
  assert.deepEqual(said().at(-1), [false, 2, true, false])
  assert.deepEqual([playback.method.value, playback.isBurnt()], ['Transcode', true])
})
test('something that is paused before it is open stays paused', async () => {
  const songs = ['one', 'two'].map((Id) => ({ ...film(Id), Type: 'Audio' }) as Item), sound = engine.audio as unknown as Media
  let isAway = false
  server(songs, () => (isAway ? new Response(null, { status: 502 }) : undefined))
  retrying.seconds = 0.05
  const opens = async (at: number) => { await until(() => playback.source.value?.Id === songs[at].Id); await wait(20); sound.arrives(); await wait(20) }
  try {
    slowness = 100
    playback.playList(songs)
    await wait(20)
    playback.pause()
    await opens(0)
    assert.deepEqual([sound.paused, playback.isPreparing.value], [true, false])
    playback.resume()
    assert.equal(sound.paused, false)
    // Someone who changes their mind in the meantime hears it.
    playback.next()
    await wait(20)
    playback.pause()
    playback.resume()
    await opens(1)
    assert.equal(sound.paused, false)
    // The same while the server is away: at the first try, and at a later one.
    for (const stop of [playback.pause, () => playback.setSleepTimer({ at: Date.now(), minutes: 0 })]) for (const tries of [0, 2]) {
      isAway = true
      const before = asks('one').length
      playback.jump(playback.queue.value[0].key)
      await until(() => asks('one').length > before + tries || (!tries && playback.isPreparing.value))
      await until(() => playback.isPreparing.value)
      stop()
      await wait(20)
      const known = asks('one').length
      isAway = false
      await wait(400)
      assert.ok(asks('one').length <= known + 1, 'it asked again')
      assert.equal(sound.paused, true)
      playback.stop()
      playback.playList(songs, 1)
      await opens(1)
    }
  } finally { retrying.seconds = 5 }
})
test("a paused film doesn't bring its old place back over what was watched elsewhere since", async () => {
  server([film('one')])
  let changes = 0
  playback.onLibraryChange = () => { changes++ }
  try {
    await pauseAt(film('one'), 600, 100)
    const before = progress()
    for (const time of [61_000, 200_000, 8 * 3_600_000]) { ahead += time; await wait(300) }
    assert.equal(progress(), before)
    // The server closed it by now, so going on is a new start.
    playback.resume()
    video.tell('playing')
    await wait(20)
    assert.deepEqual(sentTo('/Sessions/Playing').map((one) => one.body.PositionTicks / TICKS), [0, 100])
    playback.pause()
    ahead += 400_000
    await wait(300)
    // Someone who chooses another place wants that one.
    playback.seek(200)
    video.tell('seeked')
    assert.deepEqual([sentTo('/Sessions/Playing').length, sentTo('/Sessions/Playing').at(-1)!.body.PositionTicks / TICKS], [3, 200])
    ahead += 400_000
    await wait(300)
    const known = changes
    playback.stop()
    await wait(20)
    assert.deepEqual([sentTo('/Sessions/Playing/Stopped').length, changes], [0, known + 1])
  } finally { playback.onLibraryChange = () => {} }
})
test('what is playing goes on with the new sign-in when the same person signs in anew', async () => {
  const again = (token: string) => { accounts.add({ User: { Id: 'ada', Name: 'Ada' }, AccessToken: token } as never); playback.renew() }
  const tokens = (path: string) => sentTo(path).map((one) => /Token="([^"]+)"/.exec(one.headers.Authorization)?.[1])
  server([film('one'), channel('two')])
  await pauseAt(film('one'), 600, 100)
  playback.resume()
  again('token-a')
  await wait(20)
  assert.equal(asks('one').length, 1, 'nothing changed, and it was opened again')
  again('token-b')
  await until(() => asks('one').length === 2)
  await wait(20)
  video.arrives()
  await until(() => sentTo('/Sessions/Playing').length === 2)
  assert.deepEqual([video.paused, playback.now(), video.src.includes('token-b')], [false, 100, true])
  playback.stop()
  await wait(20)
  assert.deepEqual([tokens('/Sessions/Playing'), tokens('/Sessions/Playing/Stopped')], [['token-a', 'token-b'], ['token-b']])
  // A channel that's open for them stays the same one, and is let go with the new sign-in.
  playback.playList([channel('two')])
  await until(() => asks('two').length)
  await wait(20)
  again('token-c')
  await until(() => asks('two').length === 2)
  await wait(20)
  playback.stop()
  await wait(20)
  assert.deepEqual([streams, closed(), tokens('/LiveStreams/Close')], [1, ['stream1'], ['token-c']])
  // Before the first answer is there, it's asked for again.
  slowness = 60
  playback.playList([film('one')])
  await wait(20)
  again('token-d')
  await until(() => playback.source.value)
  assert.equal(playback.error.value, null)
  assert.equal(tokens('/Items/one/PlaybackInfo').at(-1), 'token-d')
})
test('music goes on by itself once the server is back, unless someone stopped it', async () => {
  const songs = ['one', 'two', 'three'].map((Id) => ({ ...film(Id), Type: 'Audio' }) as Item), sound = engine.audio as unknown as Media
  let isAway = false
  server([...songs, film('four')], () => (isAway ? new Response(null, { status: 502 }) : undefined))
  retrying.seconds = 0.05
  try {
    playback.playList(songs)
    await until(() => asks('one').length)
    await wait(20)
    sound.arrives()
    isAway = true
    playback.next()
    await until(() => asks('two').length > 2)
    assert.ok(playback.message.value)
    playback.message.value = null
    await wait(200)
    assert.equal(playback.message.value, null, 'it said so again')
    isAway = false
    await until(() => playback.source.value?.Id === 'two')
    assert.equal(playback.error.value, null)
    sound.arrives()
    isAway = true
    playback.next()
    await until(() => playback.error.value)
    playback.pause()
    const before = asks('three').length
    await wait(200)
    assert.equal(asks('three').length, before)
    // Much later it would only be a fright.
    playback.toggle()
    await until(() => asks('three').length > before + 1)
    ahead += 400_000
    await wait(200)
    isAway = false
    await wait(200)
    assert.ok(playback.error.value)
    // Someone looks at a film, and there's a button to try again.
    isAway = true
    playback.playList([film('four')])
    await until(() => playback.error.value)
    await wait(200)
    assert.equal(asks('four').length, 1)
  } finally { retrying.seconds = 5 }
})
test("what was still being looked up for one person doesn't play for the next", async () => {
  const songs = ['one', 'two'].map((Id) => ({ ...film(Id), Type: 'Audio' }) as Item)
  server(songs, ({ path, query }) => (path === '/Items' && query.get('artistIds') ? { Items: songs } : undefined))
  late = [['artistIds', 50]]
  const playing = playback.play({ Id: 'artist', Type: 'MusicArtist', IsFolder: true } as Item)
  await wait(20)
  accounts.add({ User: { Id: 'leo', Name: 'Leo' }, AccessToken: 'token-l' } as never)
  playback.leave()
  await playing
  await wait(20)
  assert.deepEqual([playback.queue.value, asks('one')], [[], []])
})
test('the limit goes by where this browser is now', async () => {
  let where: unknown = { IsInNetwork: false }
  server([film('one')], ({ path }) => (path === '/System/Endpoint' ? where instanceof Response ? where.clone() : where : undefined))
  change({ awayBitrate: 3_000_000 })
  const limit = async () => { playback.locate(); await wait(20); playback.playList([film('one')]); await wait(20); return asks('one').at(-1)!.body.MaxStreamingBitrate }
  try {
    assert.equal(await limit(), 3_000_000)
    // The server doesn't say, so it's still where it was.
    where = new Response(null, { status: 502 })
    assert.equal(await limit(), 3_000_000)
    where = { IsInNetwork: true }
    assert.equal(await limit(), 1_000_000_000)
  } finally { change({ awayBitrate: 0 }) }
})
test("something a group can't have says so, and the player closes", async () => {
  server([film('one'), film('two')])
  joined()
  patience.seconds = 0.3
  try {
    await playback.play(film('one'))
    assert.deepEqual(sentTo('/SyncPlay/SetNewQueue').map((one) => one.body.PlayingQueue), [['one']])
    assert.deepEqual([playback.showsPlayer.value, playback.isPreparing.value], [false, false])
    assert.match(playback.message.value ?? '', /group/)
    // One that it does take comes back from the server.
    patience.seconds = 10
    playback.message.value = null
    const playing = playback.play(film('two'))
    await until(() => sentTo('/SyncPlay/SetNewQueue').length === 2)
    group('NewPlaylist', ['two'])
    await playing
    await until(() => asks('two').length)
    assert.deepEqual([playback.entry.value?.item.Id, playback.message.value], ['two', null])
  } finally { patience.seconds = 10 }
})
test("without a group anymore, what's chosen plays by itself", async () => {
  server([film('one')])
  joined()
  const playing = playback.play(film('one'))
  await until(() => sentTo('/SyncPlay/SetNewQueue').length)
  sync.handle({ type: 'SyncPlayGroupUpdate', data: { Type: 'NotInGroup', Data: '' } } as never)
  await until(() => asks('one').length)
  await playing
  assert.deepEqual([sync.isActive.value, playback.entry.value?.item.Id], [false, 'one'])
})
test('after the connection was cut, someone is back in their group without the film starting again', async () => {
  server([film('one'), film('two')])
  joined()
  group('NewPlaylist', ['one'])
  await until(() => asks('one').length)
  await wait(20)
  video.arrives()
  video.tell('canplay')
  await until(() => sentTo('/SyncPlay/Ready').length)
  await sync.reconnect()
  assert.deepEqual(sentTo('/SyncPlay/Join').map((one) => one.body), [{ GroupId: 'group' }])
  joined()
  group('NewPlaylist', ['one'], 0, { StartPositionTicks: 40 * TICKS })
  await until(() => sentTo('/SyncPlay/Ready').length === 2)
  assert.deepEqual([asks('one').length, playback.now(), sync.isActive.value], [1, 40, true])
  // The group is gone when the server was started anew. What's on goes on alone.
  await sync.reconnect()
  sync.handle({ type: 'SyncPlayGroupUpdate', data: { Type: 'GroupDoesNotExist', Data: '' } } as never)
  playback.resume()
  assert.deepEqual([sync.isActive.value, playback.isActive.value, video.paused], [false, true, false])
  assert.ok(playback.message.value)
})
test('a group watches at the usual speed, and what someone chose is there again afterwards', async () => {
  server([film('one')])
  playback.setSpeed(2)
  joined()
  group('NewPlaylist', ['one'])
  await until(() => asks('one').length)
  await wait(20)
  video.arrives()
  assert.deepEqual([video.playbackRate, playback.canChangeSpeed.value, playback.speed.value], [1, false, 2])
  // It goes on alone, and then someone is let in while they're watching.
  sync.reset()
  assert.deepEqual([video.playbackRate, playback.canChangeSpeed.value], [2, true])
  joined()
  group('NewPlaylist', ['one'])
  await wait(20)
  assert.equal(video.playbackRate, 1)
})
test('closing wins over the playlist from a Join already sent to the server', async () => {
  server([film('one'), film('two')])
  joined()
  group('NewPlaylist', ['one'])
  await until(() => asks('one').length)
  await sync.reconnect()
  assert.equal(sentTo('/SyncPlay/Join').length, 1)
  playback.stop()
  joined()
  group('NewPlaylist', ['one'])
  await wait()
  assert.equal(sync.canRejoin.value, true)
  assert.equal(playback.isActive.value, false)
  assert.equal(sentTo('/SyncPlay/SetIgnoreWait').at(-1)?.body.IgnoreWait, true)
  group('NewPlaylist', ['two'])
  await until(() => asks('two').length)
  assert.equal(sync.isShared.value, true)
})
test('losing membership after Back keeps a delayed Join from reopening the player', async () => {
  server([film('one')])
  joined()
  group('NewPlaylist', ['one'])
  await until(() => asks('one').length)
  await sync.reconnect()
  playback.stop()
  sync.handle({ type: 'SyncPlayGroupUpdate', data: { Type: 'NotInGroup' } } as never)
  assert.equal(sync.isActive.value, false)
  joined()
  group('NewPlaylist', ['one'])
  assert.equal(sync.isActive.value, false)
  assert.equal(playback.isActive.value, false)
  await sync.join({ GroupId: 'group' })
  joined()
  group('NewPlaylist', ['one'])
  await until(() => asks('one').length === 2)
  assert.equal(sync.isShared.value, true)
})
test('Leave ignores an earlier Join until the viewer deliberately joins again', async () => {
  server([film('one')])
  joined()
  await sync.reconnect()
  assert.equal(sentTo('/SyncPlay/Join').length, 1)
  sync.leave()
  sync.handle({ type: 'SyncPlayGroupUpdate', data: { Type: 'GroupLeft', GroupId: 'group' } } as never)
  joined()
  group('NewPlaylist', ['one'])
  assert.equal(sync.isActive.value, false)
  assert.equal(playback.isActive.value, false)
  await sync.join({ GroupId: 'group' })
  joined()
  group('NewPlaylist', ['one'])
  await until(() => asks('one').length)
  assert.equal(sync.isShared.value, true)
  assert.equal(sentTo('/SyncPlay/Join').length, 2)
})
test('an older snapshot after closing leaves the queue intact and the next group selection opens', async () => {
  server([film('one'), film('two')])
  joined()
  group('NewPlaylist', ['one'], 0, { LastUpdate: utc(2000) })
  await until(() => asks('one').length)
  await sync.reconnect()
  playback.stop()
  joined()
  group('NewPlaylist', [], 0, { LastUpdate: utc(1000) })
  assert.equal(sync.canRejoin.value, true)
  assert.equal(playback.isActive.value, false)
  group('NewPlaylist', ['two'], 0, { LastUpdate: utc(3000) })
  assert.equal(sync.isShared.value, true)
  await until(() => asks('two').length)
  assert.equal(playback.entry.value?.item.Id, 'two')
})
test('closing during reconnect cancels the join and an earlier connection cannot join twice', async () => {
  server([film('one')])
  joined()
  group('NewPlaylist', ['one'])
  await until(() => asks('one').length)
  const old = sync.reconnect(wait(30))
  await sync.reconnect()
  await old
  assert.equal(sentTo('/SyncPlay/Join').length, 1)
  joined()
  const returning = sync.reconnect(wait(30))
  playback.stop()
  await returning
  assert.equal(sentTo('/SyncPlay/Join').length, 1)
  assert.equal(sync.canRejoin.value, true)
})
test("someone who closed the video isn't brought back to it by a new connection", async () => {
  server([film('one')])
  joined()
  group('NewPlaylist', ['one'])
  await until(() => asks('one').length)
  playback.stop()
  await sync.reconnect()
  assert.equal(sentTo('/SyncPlay/Join').length, 0)
  assert.equal(sync.isActive.value, false)
  assert.ok(playback.message.value)
})
test("what's asked before someone is back in their group doesn't end it", async () => {
  const told = (Type: string) => sync.handle({ type: 'SyncPlayGroupUpdate', data: { Type, Data: '' } } as never)
  server([film('one')])
  joined()
  group('NewPlaylist', ['one'])
  await until(() => asks('one').length)
  const back = sync.reconnect(wait(30))
  told('NotInGroup')
  await back
  assert.equal(sentTo('/SyncPlay/Join').length, 1)
  joined()
  assert.equal(sync.isActive.value, true)
  told('NotInGroup')
  assert.equal(sync.isActive.value, false)
  // Someone who leaves in the meantime stays out.
  joined()
  const late = sync.reconnect(wait(30))
  sync.leave()
  await late
  assert.equal(sentTo('/SyncPlay/Join').length, 1)
})
test("what someone picks just before they're back in their group is played in it", async () => {
  // Back after a moment, back a little later, and picked while there was no connection to hear anything over.
  for (const [time, isTold] of [[20, true], [400, true], [400, false]] as const) {
    playback.stop()
    sync.reset()
    server([film('one')])
    joined()
    const back = sync.reconnect(wait(time)), playing = playback.play(film('one'))
    await until(() => sentTo('/SyncPlay/SetNewQueue').length)
    if (isTold) sync.handle({ type: 'SyncPlayGroupUpdate', data: { Type: 'NotInGroup', Data: '' } } as never)
    await back
    joined()
    group('NewPlaylist', [])
    await until(() => sentTo('/SyncPlay/SetNewQueue').length === 2)
    group('NewPlaylist', ['one'])
    await playing
    await until(() => asks('one').length)
    assert.deepEqual([sync.isShared.value, playback.entry.value?.item.Id, playback.message.value], [true, 'one', null])
  }
})
test("someone's own music has nothing to do with a group that has nothing on", async () => {
  const song = { ...film('one'), Type: 'Audio' } as Item
  server([song])
  playback.playList([song])
  await until(() => asks('one').length)
  joined()
  playback.stop()
  assert.equal(sync.isAway.value, false)
  await sync.reconnect()
  assert.equal(sentTo('/SyncPlay/Join').length, 1)
})
test("Pause works in a group when the server can't be reached", async () => {
  let isAway = false
  server([film('one')], ({ path }) => (isAway && path.startsWith('/SyncPlay') ? new Response(null, { status: 502 }) : undefined))
  joined()
  group('NewPlaylist', ['one'])
  await until(() => asks('one').length)
  await wait(20)
  video.arrives()
  playback.applyPlay()
  isAway = true
  playback.pause()
  await until(() => video.paused)
})

test('quick skips accumulate while the group processes the first one, even if an earlier command arrives', async () => {
  await together()
  let release!: () => void
  server([film('one')], ({ path }) => {
    if (path === '/SyncPlay/Seek' && !release) return new Promise((resolve) => { release = () => resolve({}) })
  })
  playback.skip(10)
  playback.skip(10)
  command('Seek', 10)
  playback.skip(10)
  assert.deepEqual(sentTo('/SyncPlay/Seek').map(({ body }) => body.PositionTicks), [10 * TICKS])
  release()
  await until(() => sentTo('/SyncPlay/Seek').length === 2)
  assert.equal(sentTo('/SyncPlay/Seek')[1].body.PositionTicks, 30 * TICKS)
  command('Seek', 30)
  assert.equal(playback.now(), 30)
})
test('a group cannot be paused or put out of step by a frame key', async () => {
  await together()
  command('Unpause', 7)
  playback.step(1)
  playback.step(-1)
  assert.deepEqual([video.paused, video.currentTime, sentTo('/SyncPlay/Pause').length], [false, 7, 0])
})
test('a failed playback command leaves the group with an explanation, instead of starting alone', async () => {
  await together()
  server([film('one')], ({ path }) => path === '/SyncPlay/Unpause' ? new Response(null, { status: 502 }) : undefined)
  playback.resume()
  await wait(30)
  assert.equal(sync.isActive.value, false)
  assert.equal(playback.message.value, 'Lost contact with the group.')
  assert.equal(video.paused, true)
})
test('a frame still missing after the deadline is never reported as ready', async (t) => {
  let now = 1000
  t.mock.method(performance, 'now', () => now)
  await together()
  video.readyState = 2
  command('Seek', 30)
  now += 31_000
  await wait(280)
  assert.equal(sentTo('/SyncPlay/Ready').length, 1)
  assert.equal(sync.canRejoin.value, true)
  assert.equal(sentTo('/SyncPlay/SetIgnoreWait').at(-1)?.body.IgnoreWait, true)
})
test('a late group list from another account never becomes visible', async () => {
  let release!: () => void
  server([], ({ path }) => {
    if (path === '/SyncPlay/List') return new Promise((resolve) => { release = () => resolve([{ GroupName: 'Private' }]) })
  })
  const asking = sync.lookUp()
  await until(() => !!release)
  accounts.add({ User: { Id: 'leo', Name: 'Leo' }, AccessToken: 'token-b' } as never)
  sync.reset()
  release()
  await asking
  assert.deepEqual(sync.groups.peek(), [])
})
test('stepping away discards any unsent skips', async () => {
  await together()
  let release!: () => void
  server([film('one')], ({ path }) => {
    if (path === '/SyncPlay/Seek' && !release) return new Promise((resolve) => { release = () => resolve({}) })
  })
  playback.skip(10)
  playback.skip(10)
  sync.stepAway()
  release()
  await wait(20)
  assert.equal(sentTo('/SyncPlay/Seek').length, 1)
})

test('a failed group opening releases everyone else and Try again joins at their latest position', async () => {
  let broken = true
  server([film('one')], ({ path }) => broken && path.endsWith('/PlaybackInfo') ? { MediaSources: [] } : undefined)
  joined()
  group('NewPlaylist', ['one'])
  await until(() => playback.error.value)
  assert.equal(sync.canRejoin.value, true)
  assert.deepEqual(sentTo('/SyncPlay/SetIgnoreWait').map((one) => one.body.IgnoreWait), [true])
  assert.equal(sentTo('/SyncPlay/Ready').length, 0)
  command('Pause', 42)
  broken = false
  playback.reload()
  await until(() => video.src)
  video.arrives()
  video.tell('canplay')
  await until(() => sentTo('/SyncPlay/Ready').length)
  assert.equal(playback.error.value, null)
  assert.equal(sync.isShared.value, true)
  assert.deepEqual(sentTo('/SyncPlay/SetIgnoreWait').map((one) => one.body.IgnoreWait), [true, false])
  assert.deepEqual(sentTo('/SyncPlay/Ready').map((one) => one.body.PositionTicks), [42 * TICKS])
})

test('a failed seek releases the group without reporting the old frame and retries the failed file', async () => {
  await together()
  let broken = true
  server([film('one')], ({ path }) => broken && path.endsWith('/PlaybackInfo') ? new Response(null, { status: 500 }) : undefined)
  video.readyState = 2
  command('Seek', 30)
  engine.on.failed('decoder stopped')
  await until(() => playback.error.value)
  video.tell('canplay')
  await wait(250)
  assert.deepEqual(sentTo('/SyncPlay/SetIgnoreWait').map((one) => one.body.IgnoreWait), [true])
  assert.equal(sentTo('/SyncPlay/Ready').length, 0)
  assert.ok(sync.canRejoin.value)
  broken = false
  await sync.rejoin()
  assert.equal(asks('one').length, 2)
  video.arrives()
  video.tell('canplay')
  await until(() => sentTo('/SyncPlay/Ready').length)
  assert.deepEqual(sentTo('/SyncPlay/Ready').map((one) => one.body.PositionTicks), [30 * TICKS])
})

test('an error from the previous video cannot release the group while the next entry is being looked up', async () => {
  await together()
  let release!: () => void
  server([film('one'), film('two')], ({ path, query }) => {
    if (path === '/Items' && query.get('ids') === 'two') return new Promise((resolve) => { release = () => resolve({ Items: [film('two')] }) })
    if (path === '/Items/one/PlaybackInfo') return new Response(null, { status: 500 })
  })
  group('NextItem', ['one', 'two'], 1)
  await until(() => !!release)
  engine.on.failed('old video stopped')
  await until(() => playback.error.value)
  assert.equal(sync.isShared.value, true)
  release()
  await until(() => video.src.includes('/two/'))
  video.arrives()
  video.tell('canplay')
  await until(() => sentTo('/SyncPlay/Ready').length)
  assert.equal(sentTo('/SyncPlay/SetIgnoreWait').length, 0)
  assert.deepEqual(sentTo('/SyncPlay/Ready').map((one) => one.body.PlaylistItemId), ['entry-two'])
})
