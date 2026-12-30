import { Media, serve, until, wait, type Asked } from './setup'
import assert from 'node:assert/strict'
import { after, beforeEach, test } from 'node:test'
import type { Item } from '../src/api/types'
import { engine, playback } from '../src/player/playback'
import { abilities } from '../src/player/profile'
import * as accounts from '../src/state/accounts'
import { store } from '../src/state/pages'
import { Ahead } from '../src/ui/ahead'

const later = globalThis.setTimeout
globalThis.setTimeout = ((run: () => void, time = 0) => { const timer = later(run, time); if (time > 10_000) timer.unref(); return timer }) as typeof setTimeout

const film = (Id: string, more: Partial<Item> = {}): Item => ({ Id, Type: 'Movie', Name: Id, ImageTags: {}, RunTimeTicks: 600 * 1e7, UserData: { PlaybackPositionTicks: 0 }, ...more }) as Item
const episode = (Id: string, num: number, more: Partial<Item> = {}): Item => ({ Id, Type: 'Episode', Name: `Episode ${num}`, SeriesId: 'show-1', ParentIndexNumber: 1, IndexNumber: num, RunTimeTicks: 600 * 1e7, UserData: { PlaybackPositionTicks: 0 }, ...more }) as Item
const song = (Id: string): Item => ({ Id, Type: 'Audio', Name: Id, RunTimeTicks: 240 * 1e7, UserData: { PlaybackPositionTicks: 0 } }) as Item

const video = () => engine.video as unknown as Media

let asked: Asked[] = []
let ahead: Ahead

accounts.add({ User: { Id: 'ada', Name: 'Ada' }, AccessToken: 'token-start' } as never)

beforeEach(async () => {
  ahead?.reset()
  ahead?.away(true)
  playback.stop()
  playback.forget()
  store.clear()
  await wait(20)
  ahead = new Ahead()
})

after(() => {
  ahead?.reset()
  ahead?.away(true)
  playback.stop()
  accounts.showSignIn()
})

test('hasStarted flips immediately when the first frame arrives instead of waiting for the 250ms tick', async () => {
  asked = serve(({ path }) => {
    if (path.endsWith('/PlaybackInfo')) return { PlaySessionId: 's1', MediaSources: [{ Id: 'm1', Container: 'mp4', SupportsDirectPlay: true, MediaStreams: [{ Index: 0, Type: 'Video', Codec: 'h264' }, { Index: 1, Type: 'Audio', Codec: 'aac' }] }] }
    if (path === '/Items/m1') return film('m1')
    return { Items: [] }
  })
  playback.getReady(film('m1'), false)
  await until(() => playback.readyFor(film('m1')).isKnown)
  const playing = playback.play(film('m1'))
  await until(() => !!video().src)
  const arrivedAt = performance.now()
  video().arrives(600)
  const flipMs = performance.now() - arrivedAt
  assert.equal(playback.hasPicture.value, true)
  assert.equal(playback.hasStarted.value, true)
  assert.ok(flipMs < 100, `expected < 100ms after first frame, got ${flipMs.toFixed(1)}ms`)
  await playing
})

test('episode playback starts immediately without waiting for the series episode list, then widens the queue', async () => {
  let releaseEpisodes = () => {}
  const episodesGate = new Promise<void>((resolve) => { releaseEpisodes = resolve })
  const ep1 = episode('ep-1', 1), ep2 = episode('ep-2', 2), ep3 = episode('ep-3', 3)
  asked = serve(async ({ path }) => {
    if (path === '/Shows/show-1/Episodes') { await episodesGate; return { Items: [ep1, ep2, ep3] } }
    if (path.endsWith('/PlaybackInfo')) return { PlaySessionId: 's2', MediaSources: [{ Id: 'ep-2', Container: 'mp4', SupportsDirectPlay: true, MediaStreams: [{ Index: 0, Type: 'Video', Codec: 'h264' }, { Index: 1, Type: 'Audio', Codec: 'aac' }] }] }
    if (path === '/Items/ep-2') return ep2
    return { Items: [] }
  })
  const start = performance.now()
  const playing = playback.play(ep2)
  await until(() => !!video().src)
  video().arrives(600)
  await playing
  const elapsed = performance.now() - start
  assert.equal(playback.hasStarted.value, true)
  assert.equal(playback.queue.value.map((one) => one.item.Id).join(','), 'ep-2')
  assert.ok(elapsed < 100, `expected < 100ms before episodes resolved, got ${elapsed.toFixed(1)}ms`)
  releaseEpisodes()
  await until(() => playback.queue.value.length === 3)
  assert.deepEqual(playback.queue.value.map((one) => one.item.Id), ['ep-1', 'ep-2', 'ep-3'])
  assert.equal(playback.index.value, 1)
})

test('a slow item detail response never blocks playback startup', async () => {
  let releaseItem = () => {}
  const itemGate = new Promise<void>((resolve) => { releaseItem = resolve })
  asked = serve(async ({ path }) => {
    if (path === '/Items/m-slow') { await itemGate; return film('m-slow', { Overview: 'Loaded later' }) }
    if (path.endsWith('/PlaybackInfo')) return { PlaySessionId: 's3', MediaSources: [{ Id: 'm-slow', Container: 'mp4', SupportsDirectPlay: true, MediaStreams: [{ Index: 0, Type: 'Video', Codec: 'h264' }, { Index: 1, Type: 'Audio', Codec: 'aac' }] }] }
    return { Items: [] }
  })
  const start = performance.now()
  const playing = playback.play(film('m-slow'))
  await until(() => !!video().src)
  video().arrives(600)
  await playing
  const elapsed = performance.now() - start
  assert.equal(playback.hasStarted.value, true)
  assert.ok(elapsed < 100, `expected < 100ms while /Items/m-slow is held, got ${elapsed.toFixed(1)}ms`)
  releaseItem()
  await until(() => playback.item.value?.Overview === 'Loaded later')
})

test('late item details preserve user seeks and reconcile preferred tracks', async () => {
  let releaseItem = () => {}
  const itemGate = new Promise<void>((resolve) => { releaseItem = resolve })
  const streams = [
    { Index: 0, Type: 'Video', Codec: 'h264' },
    { Index: 1, Type: 'Audio', Codec: 'aac', Language: 'eng' },
    { Index: 2, Type: 'Subtitle', Codec: 'subrip', Language: 'eng', DeliveryMethod: 'External', DeliveryUrl: '/sub.srt' },
  ]
  asked = serve(async ({ path }) => {
    if (path === '/Items/m-late') {
      await itemGate
      return film('m-late', {
        UserData: { PlaybackPositionTicks: 90 * 1e7, LastPlayedDate: '2026-02-02T00:00:00Z' },
        MediaSources: [{ Id: 'm-late', Container: 'mp4', DefaultAudioStreamIndex: 1, DefaultSubtitleStreamIndex: 2, MediaStreams: streams }],
      } as Partial<Item>)
    }
    if (path.endsWith('/PlaybackInfo')) {
      return { PlaySessionId: 's5', MediaSources: [{ Id: 'm-late', Container: 'mp4', SupportsDirectPlay: true, DefaultAudioStreamIndex: 1, MediaStreams: streams }] }
    }
    return { Items: [] }
  })
  const listed = film('m-late', { UserData: { PlaybackPositionTicks: 10 * 1e7, LastPlayedDate: '2026-01-01T00:00:00Z' } })
  const playing = playback.play(listed)
  await until(() => !!video().src)
  video().arrives(600)
  await playing
  // User manually seeks to 240s before late details arrive with saved position 90s and default subtitle 2.
  playback.seek(240)
  assert.equal(playback.position.value, 240)
  releaseItem()
  await until(() => playback.subtitleIndex.value === 2)
  // User's manual seek must not be overwritten by the late 90s server position.
  assert.equal(playback.position.value, 240)
})

test('cinema mode multipart widening waits for intros and preserves both intro and additional parts', async () => {
  let releaseIntros = () => {}
  const introsGate = new Promise<void>((resolve) => { releaseIntros = resolve })
  const { change, settings } = await import('../src/state/preferences')
  const prevCinema = settings.value.cinemaMode
  change({ cinemaMode: true })
  try {
    asked = serve(async ({ path }) => {
      if (path.endsWith('/Intros')) { await introsGate; return { Items: [film('intro-1', { Type: 'Video' })] } }
      if (path.endsWith('/AdditionalParts')) return { Items: [film('part-2')] }
      if (path.endsWith('/PlaybackInfo')) return { PlaySessionId: 's6', MediaSources: [{ Id: '1', Container: 'mp4', SupportsDirectPlay: true, MediaStreams: [{ Index: 0, Type: 'Video', Codec: 'h264' }] }] }
      return { Items: [] }
    })
    const playing = playback.play(film('multi-1', { PartCount: 2 }))
    // AdditionalParts resolves immediately while Intros is still held.
    await until(() => asked.some((one) => one.path.endsWith('/AdditionalParts')))
    await wait(20)
    releaseIntros()
    await until(() => !!video().src)
    video().arrives(600)
    await playing
    await until(() => playback.queue.value.map((one) => one.item.Id).join(',') === 'intro-1,multi-1,part-2')
    assert.deepEqual(playback.queue.value.map((one) => one.item.Id), ['intro-1', 'multi-1', 'part-2'])
    assert.equal(playback.index.value, 0)
  } finally {
    change({ cinemaMode: prevCinema })
  }
})

test('late item details reload when switching between two burned-in subtitle tracks', async () => {
  const prevHls = abilities().playsHls
  abilities().playsHls = true
  try {
    let releaseDetails = () => {}
    const detailsGate = new Promise<void>((resolve) => { releaseDetails = resolve })
    const infoRequests: Array<Record<string, unknown>> = []
    const streams = [
      { Index: 0, Type: 'Video', Codec: 'h264' },
      { Index: 1, Type: 'Audio', Codec: 'aac', Language: 'eng' },
      { Index: 2, Type: 'Subtitle', Codec: 'xsub', Language: 'eng', IsForced: true },
      { Index: 3, Type: 'Subtitle', Codec: 'xsub', Language: 'jpn', IsForced: true },
    ]
    asked = serve(async ({ path, body }) => {
      if (path.endsWith('/PlaybackInfo')) {
        const parsed = (body ?? {}) as Record<string, unknown>
        infoRequests.push(parsed)
        return {
          PlaySessionId: `s-burn-${infoRequests.length}`,
          MediaSources: [{
            Id: '1', Container: 'mkv', SupportsDirectPlay: false,
            TranscodingUrl: `/Videos/burn-1/master.m3u8?SubtitleStreamIndex=${parsed.SubtitleStreamIndex ?? 2}`,
            DefaultAudioStreamIndex: 1,
            DefaultSubtitleStreamIndex: 2,
            MediaStreams: streams,
          }],
        }
      }
      if (path.endsWith('/Items/burn-1')) {
        await detailsGate
        return film('burn-1', {
          MediaSources: [{
            Id: '1', Container: 'mkv', SupportsDirectPlay: false,
            DefaultAudioStreamIndex: 1,
            DefaultSubtitleStreamIndex: 3,
            MediaStreams: streams,
          }],
        })
      }
      return { Items: [] }
    })

    const playing = playback.play(film('burn-1'))
    await until(() => infoRequests.some((req) => req.SubtitleStreamIndex === 2))
    video().arrives(600)
    await playing
    assert.equal(playback.subtitleIndex.value, 2)

    releaseDetails()
    await until(() => infoRequests.some((req) => req.SubtitleStreamIndex === 3))
    assert.equal(playback.subtitleIndex.value, 3)
    assert.ok(infoRequests.some((req) => req.SubtitleStreamIndex === 3 && req.AlwaysBurnInSubtitleWhenTranscoding === true))
  } finally {
    abilities().playsHls = prevHls
  }
})

test('mouse press on a direct-play card and hover on an audio item prewarm immediately', async () => {
  asked = serve(({ path }) => {
    if (path.endsWith('/PlaybackInfo')) return { PlaySessionId: 's4', MediaSources: [{ Id: '1', Container: 'mp4', SupportsDirectPlay: true, MediaStreams: [] }] }
    return { Items: [] }
  })
  ahead.press(film('card-1'), true, 'mouse')
  await until(() => asked.some((one) => one.path === '/Items/card-1/PlaybackInfo'))
  assert.ok(playback.readyFor(film('card-1')).isKnown)
  ahead.pressPlay(song('track-1'), true)
  await until(() => asked.some((one) => one.path === '/Items/track-1/PlaybackInfo'))
  assert.ok(playback.readyFor(song('track-1')).isKnown)
})
