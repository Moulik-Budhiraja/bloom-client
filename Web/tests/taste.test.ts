import { serve, until, type Asked } from './setup'
import assert from 'node:assert/strict'
import { afterEach, test } from 'node:test'
import { Client } from '../src/api/client'
import { listed } from '../src/api/listing'
import type { Item } from '../src/api/types'
import { client } from '../src/state/accounts'
import { dismissNotice, notice } from '../src/state/app'
import { categoryHash, categorySources, feeds, parseCategory, type Category } from '../src/state/categories'
import { titlesRequest } from '../src/state/requests'
import { connectSeerr } from '../src/state/seerr'
import { categoryId, categoryLibrary, collectCategory, dismiss, forYou, invalidateTaste, isAvoided, isDismissed, keyOf, likes, refreshTaste, tasteCatalog, tastePlan, tasteSimilar, tasteSuggestions, tasteTiles, vote } from '../src/state/taste'

const genre = (key: string): Category => ({ kind: 'genre', key, name: key })
const film = (number: number, subject = 'Crime', played = false): Item => ({
  Id: 'movie' + number, Name: 'Movie ' + number, Type: 'Movie', Genres: [subject], ProviderIds: { Tmdb: String(number) }, UserData: { Played: played, LastPlayedDate: played ? '2026-07-01' : undefined },
})
const remote = (id: number, type = 'movie', genre = 80) => listed({ id, title: 'Outside ' + id, mediaType: type, genreIds: [genre] })!
const names = (items: Item[]) => items.map(keyOf)
const session = (key: string) => client.value = new Client('signed-in', 'ada', 'browser', '', key)
afterEach(() => { client.value = null; dismissNotice() })

function server(items: Item[] = [], history: Item[] = []) {
  const state = {
    items, history, offline: false, pause: undefined as Promise<void> | undefined,
    taste: { liked: [] as Category[], disliked: [] as Category[], unknown: true },
    wishes: { addresses: ['https://seerr.invalid'], dismissed: [] as string[] },
  }
  const answer = async ({ path, method, body, query }: Asked) => {
    if (state.offline) return new Response(null, { status: 503 })
    if (path === '/Items') return { Items: query.has('isPlayed') ? state.history : state.items }
    if (path === '/DisplayPreferences/bloomtaste' || path === '/DisplayPreferences/bloomrequests') {
      assert.equal(query.get('client'), 'Bloom')
      assert.equal(query.get('userId'), 'ada')
      const key = path.endsWith('taste') ? 'taste' : 'wishes'
      if (method === 'POST') {
        await state.pause
        state[key] = JSON.parse(body.CustomPrefs.bloom)
      }
      return { CustomPrefs: { bloom: JSON.stringify(state[key]) } }
    }
    if (path === '/bloom/seerr/connect') return { id: 1, jellyfinUserId: 'ada', permissions: 2, seesAll: true }
    if (path === '/bloom/seerr/request') return { results: [
      { id: 1, requestedBy: { id: 1 }, media: { mediaType: 'movie', tmdbId: 8 }, createdAt: '2026-12-01' },
      { id: 2, requestedBy: { id: 2 }, media: { mediaType: 'movie', tmdbId: 9 }, createdAt: '2026-12-02' },
    ] }
    if (/^\/bloom\/seerr\/movie\/\d+$/.test(path)) return { id: Number(path.split('/').pop()), keywords: [{ id: 4379 }], credits: { crew: [{ id: 4, name: 'Fran', job: 'Director' }] } }
    if (path.endsWith('/recommendations')) return { results: [{ id: 34, title: 'Beyond trending' }] }
    return { results: [] }
  }
  const asked = serve(answer)
  return { state, asked, answer }
}

test('shared category links preserve names and constraints and reject unrecognized or malformed sources', () => {
  const mix: Category = { kind: 'mix', key: 'Science fiction/1990', name: '1990s science fiction' }
  const person: Category = { kind: 'person', key: '214', name: 'Chloé & 利', picture: '/p.jpg' }
  const recent: Category = { kind: 'because', key: '/tv/21', name: 'Because you watched $1?' }
  for (const one of [...Object.values(feeds), mix, person, recent, genre('Crime')]) assert.deepEqual(parseCategory(categoryHash(one)), one)
  for (const path of ['genre?key=__proto__', 'constructor', 'mix?key=Crime%2F1980%2F', 'because?key=%2Frequest%2F1&name=Mine', 'person?key=..&name=M', 'studio?key=5']) assert.equal(parseCategory('#/category/' + path), null)
  assert.deepEqual(categorySources(recent), [{ path: '/tv/21/recommendations', type: 'tv' }])
  assert.equal(categorySources(person)[0].path, '/person/214/combined_credits')
  const [movies, shows] = categorySources(mix)
  assert.equal(movies.query?.genre, 878)
  assert.equal(shows.query?.firstAirDateLte, '1999-12-31')
  assert.equal(categorySources(feeds.new, Date.parse('2027-01-02'))[0].query?.primaryReleaseDateLte, '2027-01-02')
})

test('the catalog is shared with prefetch, and history excludes started titles and their alternate versions', async () => {
  const series = { ...film(1), Type: 'Series', Id: 'series' }, episodes = [10, 11, 12].map((id) => ({ ...film(id, 'Crime', true), Type: 'Episode', SeriesId: series.Id }))
  const first = film(1, 'Drama', true)
  const { asked } = server([first, { ...first, Id: '4k', UserData: {} }, series, film(2), film(3), { ...film(4), UserData: { PlaybackPositionTicks: 1 } }], episodes)
  const owner = session('catalog')
  const [catalog, picks] = await Promise.all([tasteCatalog(Object.create(owner)), tasteSuggestions(owner)])
  assert.equal(catalog.length, 6)
  assert.deepEqual(names(picks).sort(), ['/movie/2', '/movie/3'])
  assert.deepEqual(names(await tasteSimilar(owner, series)).sort(), ['/movie/2', '/movie/3', '/movie/4'])
  assert.equal(asked.filter((one) => one.path === '/Items').length, 2)
  await vote(genre('Crime'), false)
  assert.deepEqual(await tasteSuggestions(owner), [])
  const plan = await tastePlan(owner)
  assert.ok(plan.some((one) => one.kind === 'because' && one.key === '/tv/1'))
  assert.ok(!plan.some((one) => one.key.startsWith('Crime')))
  assert.equal(new Set(plan.map(categoryId)).size, plan.length)
})

test('a response from before a library change never replaces the newer list', async () => {
  const owner = session('changed')
  let release = () => {}
  const waiting = new Promise<void>((done) => { release = done })
  let count = 0
  serve(async ({ query }) => {
    if (query.has('isPlayed')) return { Items: [] }
    const id = ++count
    if (id === 1) await waiting
    return { Items: [film(id)] }
  })
  const slow = tasteCatalog(owner)
  invalidateTaste()
  assert.deepEqual(names(await tasteCatalog(owner)), ['/movie/2'])
  release()
  assert.deepEqual(names(await slow), ['/movie/2'])
  assert.deepEqual(names(await tasteCatalog(owner)), ['/movie/2'])
  assert.equal(count, 2)
})

test('votes and dismissals replay after an offline restart without overwriting another device or another server', async () => {
  const { state } = server(), subject = genre('Crime'), title = remote(5)
  session('home')
  state.offline = true
  await vote(subject, false)
  await dismiss(title)
  assert.equal(likes(subject), false)
  assert.ok(isDismissed(title))
  session('school')
  assert.equal(likes(subject), null)
  assert.ok(!isDismissed(title))
  state.taste.liked.push(genre('Animation'))
  state.wishes.dismissed.push('tmdb/movie/9')
  state.offline = false
  session('home')
  await refreshTaste()
  assert.deepEqual(state.taste, { liked: [genre('Animation')], disliked: [subject], unknown: true })
  assert.deepEqual(state.wishes, { addresses: ['https://seerr.invalid'], dismissed: ['tmdb/movie/5', 'tmdb/movie/9'] })
  await vote(subject, null)
  assert.deepEqual(state.taste.disliked, [])
})

test('an edit during a save is kept, and Undo belongs to the signed-in account', async () => {
  const { state, asked } = server(), subject = genre('Crime')
  session('during')
  let release = () => {}
  state.pause = new Promise<void>((done) => { release = done })
  const saving = vote(subject, true)
  await until(() => asked.some((one) => one.method === 'POST'))
  const next = vote(subject, false)
  release()
  await Promise.all([saving, next])
  assert.deepEqual(state.taste, { liked: [], disliked: [subject], unknown: true })
  const undo = notice.value?.answers[0].run
  assert.ok(undo)
  undo()
  await refreshTaste()
  assert.equal(likes(subject), true)
  await dismiss(remote(77))
  const later = notice.value?.answers[0].run
  session('another')
  later?.()
  assert.deepEqual(state.wishes.dismissed, ['tmdb/movie/77'])
})

test('Seerr recommendations respect owned, dismissed, requested, unreleased and disliked titles, even for a manager', async () => {
  const { state, asked } = server([film(1, 'Crime', true), film(2)])
  state.taste.disliked.push(genre('Horror'))
  state.wishes.dismissed.push('tmdb/movie/7')
  const owner = session('manager')
  assert.equal(await connectSeerr(), true)
  const pool = [remote(1), remote(2), remote(2, 'tv'), remote(7), remote(8), remote(9), remote(10, 'movie', 27), listed({ id: 11, title: 'Next', releaseDate: '2099-01-01' })!, remote(2, 'tv')]
  assert.deepEqual(names(await forYou(owner, pool)).sort(), ['/movie/34', '/tv/2'])
  const paths = asked.filter((one) => one.path.endsWith('/recommendations')).map((one) => one.path)
  assert.ok(paths.includes('/bloom/seerr/movie/8/recommendations'))
  assert.ok(!paths.includes('/bloom/seerr/movie/9/recommendations'))
  assert.deepEqual(names(await forYou(owner, pool, false)), ['/tv/2'])
})

test('Seerr details enrich the same interests and categories as on the Mac, including personal requests', async () => {
  const { asked } = server([film(1, 'Drama', true)])
  const owner = session('learn')
  assert.equal(await connectSeerr(), true)
  let found: Category[] = []
  const draw = (groups: { category: Category }[]) => { found = groups.map((one) => one.category) }
  await tasteTiles(owner, draw, () => true)
  assert.deepEqual(found.map(categoryId).sort(), ['person/4', 'theme/Time travel'])
  const theme = found.find((one) => one.kind === 'theme')!
  assert.deepEqual(names(await categoryLibrary(owner, theme)), ['/movie/1'])
  await vote(theme, false)
  await tasteTiles(owner, draw, () => true)
  assert.deepEqual(found.map(categoryId), ['person/4'])
  assert.equal(asked.filter((one) => /^\/bloom\/seerr\/movie\/\d+$/.test(one.path)).length, 2)
})

test('disliking a subject removes its titles even where the list itself omits the keywords', async () => {
  const { answer } = server(), owner = session('opaque')
  const theme: Category = { kind: 'theme', key: 'Time travel', name: 'Time travel' }
  serve((ask) => {
    if (ask.path === '/bloom/seerr/discover/movies' && ask.query.get('keywords') === '4379') return { results: [{ id: 42, title: 'Yesterday' }] }
    return answer(ask)
  })
  assert.ok(await connectSeerr())
  await vote(theme, false)
  const wanted = [remote(42), remote(42, 'tv')]
  const picked = await forYou(owner, wanted)
  assert.ok(names(picked).includes('/tv/42'))
  assert.ok(!names(picked).includes('/movie/42'))
  assert.ok(isAvoided(remote(42)))
  assert.ok(!isAvoided(remote(42, 'tv')))
  collectCategory(owner, theme, wanted)
  assert.ok(isAvoided(remote(42, 'tv')))
  await vote(theme, null)
  assert.ok(!isAvoided(remote(42)))
})

test('a pending preference read cannot write after the account changes', async () => {
  const { answer } = server()
  let release = () => {}
  const paused = new Promise<void>((done) => { release = done })
  const asked = serve(async (one) => {
    if (one.method === 'GET') await paused
    return answer(one)
  })
  session('first')
  const saving = vote(genre('Drama'), true)
  await until(() => asked.length === 1)
  session('second')
  release()
  await saving
  assert.equal(likes(genre('Drama')), null)
  assert.equal(asked.filter((one) => one.method === 'POST').length, 0)
})

test('similar titles alone do not fetch an entire library, and unavailable metadata falls back to Jellyfin', async () => {
  const owner = session('fallback')
  const asked = serve(({ path }) => {
    if (path === '/Items' || path.startsWith('/DisplayPreferences/')) return new Response(null, { status: 503 })
    return { Items: [film(8)] }
  })
  assert.deepEqual(names(await tasteSimilar(owner, film(1))), ['/movie/8'])
  assert.deepEqual(asked.map((one) => one.path), ['/Items/movie1/Similar'])
  assert.deepEqual(names(await tasteSuggestions(owner)), ['/movie/8'])
})

test('search includes collections and every film without waiting for recommendations, even on a large account', async () => {
  const owner = session('large'), total = 4012
  const films: Item[] = Array.from({ length: total }, (_, index) => film(index + 1))
  const items = [{ Id: 'set', Type: 'BoxSet' }, ...films]
  let release = () => {}
  const pause = new Promise<void>((done) => { release = done })
  const asked = serve(async ({ path, query }) => {
    if (path !== '/Items') return { CustomPrefs: {} }
    if (query.has('isPlayed')) { await pause; return { Items: [] } }
    return { Items: items }
  })
  const before = tasteSuggestions(owner)
  let results: Item[] = []
  const search = titlesRequest.fetch(Object.create(owner), new AbortController().signal).then((all) => { results = all })
  try {
    await until(() => results.length)
    assert.equal(results.length, total + 1)
    assert.equal(results[0].Type, 'BoxSet')
    assert.equal((await tasteCatalog(owner)).length, total)
    const library = asked.filter((one) => one.path === '/Items' && !one.query.has('isPlayed'))
    assert.equal(library.length, 1)
    const { query } = library[0]
    assert.equal(query.get('includeItemTypes'), 'Movie,Series,BoxSet')
    assert.equal(query.has('limit'), false)
    assert.equal(query.get('collapseBoxSetItems'), 'false')
    assert.ok(query.get('fields')?.split(',').includes('DateCreated'))
  } finally { release() }
  await Promise.all([search, before])
})

test('opening Your taste while Explore is still learning continues the same set of lookups', async () => {
  const films = [1, 2, 3, 4].map((id) => film(id, 'Drama', true))
  const { answer } = server(films), owner = session('switch')
  let release = () => {}, showingRow = true, facts = -1
  const pause = new Promise<void>((done) => { release = done })
  const ids: string[] = []
  serve(async (ask) => {
    if (/^\/bloom\/seerr\/movie\/\d+$/.test(ask.path)) { ids.push(ask.path); await pause }
    return answer(ask)
  })
  assert.ok(await connectSeerr())
  const row = tasteTiles(owner, () => {}, () => showingRow)
  await until(() => ids.length === 2)
  showingRow = false
  const page = tasteTiles(owner, (_, known) => { facts = known.size }, () => true)
  try { await until(() => facts === 0) } finally { release() }
  await Promise.all([row, page])
  assert.equal(facts, films.length + 1) // Also learns from the film the user requested.
  assert.equal(ids.length, facts)
  assert.equal(new Set(ids).size, facts)
})
