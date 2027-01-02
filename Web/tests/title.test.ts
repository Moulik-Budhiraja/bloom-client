import { serve, until, wait } from './setup'
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { Client } from '../src/api/client'
import { formatBadges } from '../src/api/item'
import { listed } from '../src/api/listing'
import { imdbRating, ratings } from '../src/api/ratings'
import type { Item, MediaSource } from '../src/api/types'
import { oneTileEach } from '../src/pages/title'
import { client } from '../src/state/accounts'
import { actionsFor, dismissNotice, notice, saveAction } from '../src/state/app'
import { downloads } from '../src/state/downloads'
import { enlarge, enlarged, originalArt, shrink } from '../src/state/enlarged'
import { store } from '../src/state/pages'
import { requestFor, titleRequest, type TitleData } from '../src/state/requests'
import { routeOf, startRouter } from '../src/state/router'
import { connectSeerr, seerrGet } from '../src/state/seerr'
import { facts } from '../src/ui/title-facts'

test('badges describe the copy being played and the default track of that copy', () => {
  const small: MediaSource = { MediaStreams: [{ Index: 1, Type: 'Video', Width: 1280, Height: 540 }, { Index: 2, Type: 'Audio', Channels: 2 }] }
  const item: Item = { Id: 'film', Type: 'Movie', MediaSources: [{ DefaultAudioStreamIndex: 3, MediaStreams: [
    { Index: 0, Type: 'Video', Codec: 'mjpeg', Width: 480, Height: 720 },
    { Index: 1, Type: 'Video', Width: 3840, Height: 1600, VideoRangeType: 'HDR10Plus' },
    { Index: 2, Type: 'Audio', Channels: 2 },
    { Index: 3, Type: 'Audio', Channels: 6 },
  ] }, small] }
  assert.deepEqual(formatBadges(item), ['4K', 'HDR10+', '5.1'])
  assert.deepEqual(formatBadges(item, small), ['720p', 'Stereo'])
  assert.deepEqual(formatBadges({ ...item, LocationType: 'Virtual' }), [])
  assert.deepEqual(formatBadges({ ...item, Type: 'Book' }), [])
  assert.deepEqual(formatBadges({ ...item, MediaSources: [{}], MediaStreams: [
    { Index: 1, Type: 'Video', VideoRangeType: 'DOVIWithHDR10' },
    { Index: 2, Type: 'Audio', Channels: 8, Codec: 'truehd', AudioSpatialFormat: 'DolbyAtmos' },
  ] }), ['DV', 'Atmos'])
})

test('ratings distinguish films from shows, reject implausible numbers and keep a real score of zero', async () => {
  const get = async <T>(path: string) => {
    if (path === '/movie/1/ratingscombined') return { rt: { criticsScore: 0, audienceScore: 96.7 }, imdb: { criticsScore: 8.4, criticsScoreCount: 100 } } as T
    if (path === '/tv/1/ratings') return { criticsScore: 95, audienceScore: 84 } as T
    if (path === '/movie/2/ratings') return { audienceScore: 90 } as T
    if (path === '/movie/3/ratingscombined') return { rt: { criticsScore: -1, audienceScore: 101 }, imdb: { criticsScore: 9.9, criticsScoreCount: 0 } } as T
    throw Object.assign(Error(), { status: 404 })
  }
  assert.deepEqual(await ratings('/movie/1', get), { critics: 0, audience: 97, imdb: 8.4 })
  assert.deepEqual(await ratings('/tv/1', get), { critics: 95, audience: 84, imdb: undefined })
  assert.equal((await ratings('/movie/2', get)).audience, 90)
  assert.ok(Object.values(await ratings('/movie/3', get)).every((value) => value == null))
})

test('IMDb fallback sends only the public identifier and checks the returned title', async () => {
  const seen = serve(() => ({ meta: { imdb_id: 'tt1856101', imdbRating: '8.0' } }))
  const signal = new AbortController().signal
  assert.equal(await imdbRating('tt1856101', false, signal), 8)
  await assert.rejects(imdbRating('tt1234567', true, signal))
  await assert.rejects(imdbRating('tt1234567?words', false, signal))
  assert.deepEqual(seen.map((one) => one.path), ['https://v3-cinemeta.strem.io/meta/movie/tt1856101.json', 'https://v3-cinemeta.strem.io/meta/series/tt1234567.json'])
  assert.ok(seen.every((one) => !one.query.size && !one.headers.Authorization))
})

test('a listed show and its cast open in requests, without asking Jellyfin for those ids', () => {
  const item = listed({ id: 37, mediaType: 'tv', name: 'Show', voteCount: 3, voteAverage: 7.5, seasons: [0, 1, 2].map((seasonNumber) => ({ seasonNumber })) })!
  assert.deepEqual(facts(item), ['2 seasons', '7.5'])
  assert.deepEqual(formatBadges(item), [])
  assert.equal(requestFor(item), null)
  const credits = oneTileEach([
    { Id: 'tmdb/person/31', Name: 'June', Type: 'Director' }, { Id: 'tmdb/person/31', Name: 'June', Type: 'Actor', Role: 'Cook', PrimaryImageTag: '/portrait.jpg' },
    { Id: 'tmdb/person/31', Name: 'June', Type: 'Actor', Role: 'Cook' }, { Id: 'abc', Name: 'Lou', Type: 'GuestStar', PrimaryImageTag: 'tag' },
  ])
  assert.deepEqual(credits.map((one) => one.roles), [['Cook', 'Director'], ['Guest']])
  assert.equal(credits[0].Seerr?.profilePath, '/portrait.jpg')
  assert.deepEqual(routeOf(credits[0]), { page: 'request', id: 'person-31' })
  assert.equal(requestFor(credits[0]), null)
  assert.deepEqual(routeOf(credits[1]), { page: 'person', id: 'abc' })
  assert.deepEqual(credits[1].ImageTags, { Primary: 'tag' })
  assert.deepEqual(routeOf({ Id: 'studio', Type: 'Studio' }), { page: 'genre', id: 'studio' })
})

test('artwork requests full size and closes with Back or a tap, leaving the page intact', async () => {
  startRouter()
  const preview = '/Items/test/Images/Primary?maxWidth=240&quality=90&tag=old'
  assert.equal(originalArt(preview), location.origin + '/Items/test/Images/Primary?quality=90&tag=old')
  assert.equal(originalArt('https://image.tmdb.org/t/p/w342/portrait.jpg'), 'https://image.tmdb.org/t/p/original/portrait.jpg')
  const spot = { querySelector: () => ({ naturalWidth: 120, src: preview }) } as unknown as HTMLElement
  const before = location.hash
  enlarge('Portrait', spot)
  assert.equal(enlarged.value?.title, 'Portrait')
  history.back()
  await until(() => enlarged.value === null)
  enlarge('Portrait', spot)
  shrink()
  await wait()
  assert.equal(enlarged.value, null)
  assert.equal(location.hash, before)
})

const owner = new Client('token', 'ada', 'device')
const series = { Id: 'show', Type: 'Series' }, episode = { Id: 'ep', Type: 'Episode', SeasonId: 'season' }
test('the half-watched episode starts without waiting for Next Up and every way to find it asks for formats', async () => {
  let release = () => {}
  const blocked = new Promise<void>((resolve) => { release = resolve })
  const seen = serve(async ({ path }) => {
    if (path === '/Items/show') return series
    if (path === '/Shows/NextUp') await blocked
    if (path === '/Shows/show/Seasons') return { Items: [{ Id: 'season' }] }
    if (path === '/Items') return { Items: [episode] }
    return { Items: [] }
  })
  const page = titleRequest('show', undefined, series).fetch(owner, new AbortController().signal)
  try {
    assert.deepEqual((await Promise.race([page, wait(500).then(() => null)]))?.upNext, episode)
    const positions = seen.filter(({ path }) => ['/Items', '/Shows/NextUp', '/Shows/show/Episodes'].includes(path))
    assert.equal(positions.length, 3)
    assert.ok(positions.every(({ query }) => query.get('fields')?.includes('MediaSources')))
    assert.ok(!seen.some(({ path }) => path.endsWith('/Similar')))
  } finally { release() }
})

test('failed requests preserve the last playable episode and extras for this account, an empty answer clears them', async () => {
  const item = { ...series, LocalTrailerCount: 1, SpecialFeatureCount: 1 }
  const saved: TitleData = { item, upNext: episode, seasons: [{ Id: 'season' }], episodes: { season: [episode] }, trailer: { Id: 'trailer' }, extras: [{ Id: 'extra' }], collections: [{ Id: 'box' }], similar: [] }
  const request = titleRequest(item.Id, undefined, item), signal = new AbortController().signal
  store.set('ada/' + request.key, saved)
  let fails = true
  serve(({ path }) => path.endsWith('/Items/show') ? item : fails ? new Response(null, { status: 503 }) : { Items: [] })
  assert.deepEqual(await request.fetch(owner, signal), saved)
  const other = await request.fetch(new Client('other', 'ada', 'device', 'https://second.example', 'other'), signal)
  assert.equal(other.upNext, null)
  assert.deepEqual(other.extras, [])
  fails = false
  const cleared = await request.fetch(owner, signal)
  assert.equal(cleared.upNext, null)
  assert.deepEqual(cleared.extras, [])
  assert.equal(cleared.trailer, undefined)
  store.clear()
})

test('the title and menu share download state and confirm removal for the correct account', () => {
  const item = { Id: 'film', Name: 'The Steps', Type: 'Movie' }
  const entry = { item, account: owner.accountKey, created: 1, file: 'file', total: 10, bytes: 10, progress: 1, complete: true }
  const before = client.value
  try {
    client.value = owner
    for (const [part, expected] of [
      [{ complete: false }, 'Manage download'], [{ complete: false, paused: true }, 'Resume download'],
      [{ complete: false, error: 'No space' }, 'Resume download'], [{}, 'Remove download'],
    ] as const) {
      downloads.value = [{ ...entry, ...part }]
      assert.equal(saveAction(item).title, expected)
      assert.ok(actionsFor(item).some((action) => action.title === expected))
    }
    saveAction(item).run()
    assert.equal(notice.value?.text, 'Remove the download of The Steps?')
    assert.deepEqual(notice.value?.answers.map((answer) => answer.title), ['Remove', 'Keep'])
    notice.value?.answers[1].run()
    assert.equal(notice.value, null)
    assert.equal(downloads.value.length, 1)
    client.value = new Client('else', 'eve', 'device')
    assert.equal(saveAction(item).title, 'Download')
  } finally {
    dismissNotice()
    downloads.value = []
    client.value = before
  }
})

test('a slow extras row does not hold up a playable show or lose extras when they arrive', async () => {
  const item = { ...series, SpecialFeatureCount: 1 }
  let release = () => {}
  const blocked = new Promise<void>((resolve) => { release = resolve })
  serve(async ({ path }) => {
    if (path === '/Items/show') return item
    if (path === '/Items') return { Items: [episode] }
    if (path.endsWith('/SpecialFeatures')) { await blocked; return [{ Id: 'feature' }] }
    return { Items: [] }
  })
  let early: TitleData | undefined
  const job = titleRequest(item.Id, undefined, item, (data) => { early = data }).fetch(owner, new AbortController().signal)
  try {
    await until(() => early)
    assert.deepEqual(early?.upNext, episode)
    assert.deepEqual(early?.extras, [])
  } finally { release() }
  assert.deepEqual((await job).extras, [{ Id: 'feature' }])
})

test('cancelling ratings during connection does not send a stale request', async () => {
  const before = client.value
  try {
    client.value = owner
    const seen = serve(() => ({ id: 6, permissions: 32, jellyfinUserId: owner.userId }))
    const stop = new AbortController(), task = seerrGet('/movie/31/ratingscombined', undefined, 'GET', undefined, stop.signal)
    stop.abort()
    await assert.rejects(task, { name: 'AbortError' })
    assert.ok(!seen.some((one) => one.path.endsWith('/ratingscombined')))
  } finally {
    client.value = before
    await connectSeerr()
  }
})

test('a temporary outage marks the opening episode as a guess until resume information arrives', async () => {
  const signal = new AbortController().signal, request = titleRequest(series.Id, undefined, series)
  let resuming = false
  serve(({ path, query }) => {
    if (path === '/Items/show') return series
    if (path === '/Shows/show/Seasons') return { Items: [{ Id: 'one', IndexNumber: 1 }, { Id: 'two', IndexNumber: 2 }] }
    if (path === '/Shows/show/Episodes') return { Items: [{ ...episode, SeasonId: query.get('seasonId') }] }
    if (query.get('filters') === 'IsResumable') return resuming ? { Items: [{ ...episode, SeasonId: 'two' }] } : new Response(null, { status: 503 })
    return { Items: [] }
  })
  const guess = await request.fetch(owner, signal)
  assert.equal(guess.isGuess, true)
  assert.equal(guess.upNext?.SeasonId, 'one')
  resuming = true
  const confirmed = await request.fetch(owner, signal)
  assert.equal(confirmed.upNext?.SeasonId, 'two')
  assert.ok(!confirmed.isGuess)
})

for (const status of [403, 500]) test(`a resume error (${status}) cannot keep a stale episode over a fresh Next Up result`, async () => {
  const request = titleRequest(series.Id, undefined, series)
  store.set('ada/' + request.key, { item: series, upNext: { ...episode, Id: 'stale' }, seasons: [] })
  try {
    serve(({ path, query }) => {
      if (path === '/Items/show') return series
      if (path === '/Shows/NextUp') return { Items: [episode] }
      if (query.get('filters') === 'IsResumable') return new Response(null, { status })
      return { Items: [] }
    })
    const page = await request.fetch(owner, new AbortController().signal)
    assert.equal(page.upNext?.Id, episode.Id)
    assert.equal(!!page.isGuess, status === 500)
  } finally { store.clear() }
})

test('listed shows credit their creators and cast, movies combine screenplay and writer roles', () => {
  const made = { id: 7, name: 'June' }, cast = [{ id: 8, name: 'Sue', character: 'Jan' }]
  const details = { id: 4, name: 'Show', createdBy: [made], credits: { crew: [{ ...made, job: 'Screenplay' }, { ...made, job: 'Writer' }], cast } }
  assert.deepEqual(oneTileEach(listed(details, 'tv')!.People!).map((one) => one.roles), [['Creator'], ['Jan']])
  assert.deepEqual(oneTileEach(listed(details, 'movie')!.People!).map((one) => one.roles), [['Writer'], ['Jan']])
})

test('when resume is empty, a temporary Next Up failure keeps the last season but a refusal clears it', async () => {
  const request = titleRequest(series.Id, undefined, series), saved = { ...episode, Id: 'later', SeasonId: 'two' }
  store.set('ada/' + request.key, { item: series, upNext: saved, seasons: [] })
  try {
    for (const status of [500, 503, 429, 408, 403, 404]) {
      serve(({ path, query }) => {
        if (path === '/Items/show') return series
        if (path === '/Shows/NextUp') return new Response(null, { status })
        if (path === '/Shows/show/Seasons') return { Items: [{ Id: 'one', IndexNumber: 1 }, { Id: 'two', IndexNumber: 2 }] }
        if (path === '/Shows/show/Episodes') return { Items: [{ ...episode, Id: 'first', SeasonId: query.get('seasonId') }] }
        return { Items: [] }
      })
      const page = await request.fetch(owner, new AbortController().signal)
      const refused = status === 403 || status === 404
      assert.equal(page.upNext?.Id, refused ? 'first' : 'later', String(status))
      assert.deepEqual(Object.keys(page.episodes!), [refused ? 'one' : 'two'])
    }
  } finally { store.clear() }
})
