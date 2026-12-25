import { serve, wait, type Asked, type Media } from './setup'
import assert from 'node:assert/strict'
import { beforeEach, test } from 'node:test'
import type { Item } from '../src/api/types'
import { engine, loudness, movedTo, playback } from '../src/player/playback'
import { abilities } from '../src/player/profile'
import { sync } from '../src/player/syncplay'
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
  globalThis.fetch = (async (...all: Parameters<typeof fetch>) => { if (slowness && String(all[0]).includes('PlaybackInfo')) await wait(slowness); return answer(...all) }) as typeof fetch
}
const sentTo = (path: string) => asked.filter((one) => one.path === path)
const closed = () => sentTo('/LiveStreams/Close').map((one) => one.query.get('liveStreamId')).sort()

beforeEach(async () => {
  playback.stop()
  sync.reset()
  await wait()
  streams = 0
  slowness = 0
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
test('in a group, the press on Play starts it right away where a browser insists on a touch', async () => {
  server([film('one')])
  sync.groupName.value = 'Group'
  await playback.replaceQueue([film('one')], 0, 0, true)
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
