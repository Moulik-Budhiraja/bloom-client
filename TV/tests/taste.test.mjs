import test from 'node:test'
import assert from 'node:assert/strict'
import { wait } from './setup.mjs'
import { categories, categoryId, sources } from '../src/tasteCategories.js'
import { interests, keyOf, rankSeerr, Shelf, viewing } from '../src/tasteRanking.js'
const { app, close, open, start, top } = await import('../src/app.js')
const { Page } = await import('../src/ui.js')
const { currentTaste, refreshTaste, say, invalidateTaste } = await import('../src/tasteData.js')
const { forYou, openTaste, tasteCatalog, tasteRequests, tasteSimilar, tasteSuggestions } = await import('../src/taste.js')
const { accountKey, read } = await import('../src/store.js')

const now = Date.parse('2026-12-25T17:30:00Z'), days = (count) => new Date(now - count * 86400000).toISOString()
const movie = (number, genre = 'Crime', played = false) => ({ Id: 'm' + number, Type: 'Movie', ProviderIds: { Tmdb: String(number) }, Name: 'Movie ' + number, Genres: [genre], UserData: { Played: played } })
const choices = { liked: [], disliked: [] }
const genre = (name) => ({ kind: 'genre', key: name, name })
const ids = (items) => items.map((x) => x.Id)
const history = (items) => viewing(items, [], new Map(), now)
const suggestions = (items, prefs = choices) => new Shelf(items).suggestions(history(items), prefs, new Map(), now)
const until = async (condition) => { for (let i = 0; i < 100; i++) { if (condition()) return; await wait(5) } assert.fail('Timed out') }

test('a batch marked watched counts as one choice without burying favourites', () => {
  const batch = Array.from({ length: 12 }, (_, i) => movie(i, 'Action', true))
  batch.forEach((item, i) => { item.UserData.LastPlayedDate = new Date(now - i * 4000).toISOString() })
  const next = movie(12, 'Comedy', true)
  next.UserData.LastPlayedDate = days(1)
  const items = batch.concat(next), { liked, started } = history(items)
  assert.equal(started.size, 13)
  assert.ok(Math.abs(liked.slice(0, 12).reduce((sum, x) => sum + x.weight, 0) - 1) < 0.001)
  batch[0].UserData.IsFavorite = true
  assert.equal(history(items).liked[0].weight, 1.5)
})

test('recency breaks a tie, similar picks are spaced apart, and a second copy is still watched', async () => {
  const items = [movie(1, 'Crime', true), movie(2, 'Drama', true), movie(3), movie(4), movie(5, 'Drama'), { ...movie(1), Id: '4k' }]
  items[0].UserData.LastPlayedDate = days(400)
  items[1].UserData.LastPlayedDate = days(1)
  const picked = await suggestions(items)
  assert.equal(picked[0].Id, 'm5')
  assert.deepEqual(ids(picked).sort(), ['m3', 'm4', 'm5'])
  items[0].UserData.LastPlayedDate = days(2)
  assert.deepEqual(new Set((await suggestions(items)).slice(0, 2).map((x) => x.Genres[0])), new Set(['Crime', 'Drama']))
  assert.deepEqual(ids(new Shelf(items).similar(items[0])), ['m3', 'm4'])
  assert.deepEqual(ids(await suggestions(items, { liked: [], disliked: [genre('Crime')] })), ['m5'])
})

test('a series earns a preference after the third episode and partial films stay out of suggestions', async () => {
  const series = { ...movie(1), Type: 'Series' }, episodes = [1, 2, 3].map((n) => ({ ...movie(n, 'Crime', true), Type: 'Episode', SeriesId: series.Id }))
  const watch = (count) => viewing([series], episodes.slice(0, count), new Map(), now)
  assert.equal(watch(1).liked.length, 0)
  assert.equal(watch(1).started.has('/tv/1'), true)
  assert.equal(watch(3).liked.length, 1)
  const film = movie(2)
  film.UserData.PlaybackPositionTicks = 100
  assert.deepEqual(await suggestions([film]), [])
})

test('collections begin with the earliest unseen movie and short features come last', async () => {
  const films = [movie(1), movie(2), movie(3), movie(4)]
  films[0].ProviderIds.TmdbCollection = films[1].ProviderIds.TmdbCollection = 'collection'
  films[0].PremiereDate = '2024-04-01'
  films[1].PremiereDate = '2012-01-01'
  films[3].RunTimeTicks = 100000000
  const picks = ids(await suggestions(films))
  assert.ok(picks.indexOf('m1') > picks.indexOf('m2'))
  assert.equal(picks[3], 'm4')
})

test('the Apple category keys work for genres, subjects, makers, cast, studios, decades and languages', () => {
  const details = {
    genres: [{ id: 878 }], keywords: [{ id: 4379 }], productionCompanies: [{ id: 3 }], releaseDate: '1994-04-01', originalLanguage: 'ja',
    credits: { cast: [{ id: 1, name: 'A', profilePath: '/a.jpg' }], crew: [{ id: 2, name: 'B', job: 'Director' }, { id: 3, name: 'C', job: 'Writer' }] },
  }
  const all = categories(movie(1), details)
  assert.deepEqual(all.map(categoryId).sort(), ['decade/1990', 'genre/Crime', 'genre/Science fiction', 'language/ja', 'person/1', 'person/2', 'studio/3', 'theme/Time travel'])
  assert.equal(sources(all.find((x) => x.kind === 'theme'))[0].query.keywords, '4379')
  assert.equal(sources(all.find((x) => x.kind === 'decade'))[1].query.firstAirDateLte, '1999-12-31')
  assert.equal(sources(genre('Science fiction'))[1].query.genre, 10765)
  assert.equal(sources(all.find((x) => x.kind === 'person'))[0].path, '/person/1/combined_credits')
  assert.deepEqual(sources({ kind: 'person', key: '../person' }), [])
})

test('interests count different collections, exclude sensitive inferences and respect feedback from another device', () => {
  const items = [1, 2, 3].map((n) => movie(n, 'Drama', true)), facts = new Map()
  for (const item of items) facts.set(keyOf(item), { keywords: [{ id: 6782 }, { id: 4379 }], productionCompanies: [{ id: 420 }], collection: { id: 1 } })
  const names = (prefs) => interests(history(items).liked, facts, prefs).map((x) => categoryId(x.category))
  assert.deepEqual(names(choices), [])
  facts.get('/movie/1').collection.id = 2
  assert.deepEqual(names(choices).sort(), ['studio/420', 'theme/Time travel'])
  assert.deepEqual(names({ liked: [genre('Animation')], disliked: [{ kind: 'theme', key: 'Time travel', name: 'Time travel' }] }), ['genre/Animation', 'studio/420'])
})

test('Discover sorts movies and shows by personal fit, keeps different types with the same ID, and excludes dislikes', () => {
  const watched = { ...movie(1, 'Drama', true), ProductionYear: 1989 }
  const titles = [
    { mediaType: 'movie', id: 1, genreIds: [18] }, { mediaType: 'tv', id: 1, genreIds: [27] },
    { mediaType: 'movie', id: 2, genreIds: [18], releaseDate: '2016-01-01' }, { mediaType: 'movie', id: 3, genreIds: [18], releaseDate: '1990-01-01' },
  ]
  const picks = rankSeerr(titles, history([watched]).liked, new Map(), choices, new Set(['/movie/1']), now)
  assert.deepEqual(picks.map((x) => x.id), [3, 2, 1])
  assert.deepEqual(rankSeerr(titles, [], new Map(), { liked: [], disliked: [genre('Drama')] }, new Set(), now), [titles[1]])
})

function session(server, items = []) {
  const account = app.account = { user: 'viewer', base: 'https://test', server }
  const state = { account, saved: choices, reads: [], writes: [] }
  app.client = {
    user: account.user, forget() {},
    get: async (path, query) => {
      state.reads.push([path, query])
      if (state.away) throw Error('Offline')
      if (path === '/Items') return { Items: query.isPlayed ? [] : items }
      assert.equal(path, '/DisplayPreferences/bloomtaste')
      return { CustomPrefs: { bloom: JSON.stringify(state.saved) } }
    },
    post: async (path, body, query) => {
      assert.equal(path, '/DisplayPreferences/bloomtaste')
      assert.deepEqual(query, { userId: account.user, client: 'Bloom' })
      assert.equal(body.Client, 'Bloom')
      if (state.paused) await state.paused
      state.saved = JSON.parse(body.CustomPrefs.bloom)
      state.writes.push(state.saved)
    },
    similar: async () => [movie(13)], suggestions: async () => [movie(14)],
  }
  return state
}

test('offline feedback merges with a phone edit on reconnect, persists on restart and stays on the right server', async () => {
  const first = session('first'), state = currentTaste()
  first.away = true
  await say(state, genre('Crime'), false)
  assert.equal(read('taste ' + accountKey(first.account)).pending.length, 1)
  session('second')
  assert.deepEqual(currentTaste().choices, choices)
  const back = session('first')
  back.saved = { liked: [genre('Drama')], disliked: [], future: true }
  await refreshTaste(currentTaste())
  assert.deepEqual(back.saved, { liked: [genre('Drama')], disliked: [genre('Crime')], future: true })
  assert.equal(read('taste ' + accountKey(first.account)).pending.length, 0)
  await say(currentTaste(), genre('Crime'), null)
  assert.deepEqual(back.saved.disliked, [])
  assert.equal(first.writes.length, 0)
})

test('changes while a save is in flight are replayed over the returned account', async () => {
  const server = session('in-flight'), state = currentTaste()
  let release
  server.paused = new Promise((done) => { release = done })
  const saving = say(state, genre('Crime'), false)
  await wait(10)
  say(state, genre('Crime'), true)
  say(state, genre('Animation'), false)
  release()
  await saving
  assert.deepEqual(server.saved, { liked: [genre('Crime')], disliked: [genre('Animation')] })
  assert.equal(state.pending.length, 0)
})

test('browsing, suggestions and requests share one catalog, but hovering on a title alone never downloads it', async () => {
  const server = session('catalog', [movie(1), movie(2), movie(3, 'Animation')])
  assert.deepEqual(ids(await tasteSimilar(movie(1))), ['m13'])
  assert.equal(server.reads.length, 0)
  await Promise.all([tasteCatalog(), tasteSuggestions(), tasteCatalog()])
  assert.equal(server.reads.length, 3)
  assert.deepEqual(ids(await tasteSimilar(movie(1))), ['m2'])
  tasteRequests([{ media: { tmdbId: 4, mediaType: 'movie' }, createdAt: days(1) }])
  const pool = [1, 4, 5].map((id) => ({ id, mediaType: 'movie' }))
  assert.deepEqual((await forYou(pool)).map((x) => x.id), [5])
  invalidateTaste()
  await tasteCatalog()
  assert.equal(server.reads.length, 5)
})

test('remote opens a taste category, votes, goes back, and restores a hidden category', async () => {
  const server = session('remote', [1, 2, 3, 4].map((id) => ({ ...movie(id, 'Crime', id < 4), ProviderIds: {}, ImageTags: { Primary: 'x' } })))
  // No network or artwork needed to test a Jellyfin-only setup.
  const { write } = await import('../src/store.js')
  write('requests off ' + accountKey(server.account), true)
  const art = await import('../src/art.js')
  art.useClient({ base: 'test', image: () => 'http://test/poster.jpg' })
  start(new Page())
  const page = openTaste()
  await until(() => page.line)
  assert.equal(page.line.items[0].Id, 'genre/Crime')
  page.key('ok')
  const category = top()
  assert.equal(category.grid.count, 4)
  category.key('right'); category.key('right'); category.key('right'); category.key('right'); category.key('ok')
  await until(() => server.saved.disliked.length)
  close()
  assert.equal(page.line, page.rows.get('Not for me'))
  page.key('ok')
  top().key('right'); top().key('right'); top().key('right'); top().key('right'); top().key('ok')
  await until(() => !server.saved.disliked.length)
  close()
  assert.equal(page.line, page.rows.get('Genres'))
  close()
  art.useClient(null)
})

test('Explore starts with explicit interests and recent choices, avoids rejected rows and shows each category once', async () => {
  const { tastePlan } = await import('../src/taste.js')
  const watched = movie(2, 'Crime', true)
  watched.UserData.LastPlayedDate = days(2)
  const server = session('explore', [watched])
  server.saved = { liked: [genre('Adventure')], disliked: [genre('Drama')] }
  await tasteCatalog()
  const plan = tastePlan([genre('Crime'), genre('Drama'), genre('Adventure')])
  assert.deepEqual(plan[0], genre('Adventure'))
  assert.equal(plan[1].sources[0].path, '/movie/2/recommendations')
  assert.equal(plan.some((x) => x.name === 'Drama'), false)
  assert.equal(new Set(plan.map(categoryId)).size, plan.length)
  assert.ok(plan.some((x) => x.kind === 'theme') && plan.some((x) => x.kind === 'language'))
})

test('a paged See more feed has filters, no interest votes, preserves library copies and loads additional pages', async () => {
  const { openCategory } = await import('../src/taste.js')
  const prior = globalThis.fetch
  session('see-more', [{ ...movie(1), ImageTags: { Primary: 'id' } }])
  app.client.authorization = 'test'
  await tasteCatalog()
  const art = await import('../src/art.js')
  art.useClient({ base: 'test', image: () => 'http://test/poster.jpg' })
  const pages = []
  globalThis.fetch = async (url) => {
    const { pathname, searchParams } = new URL(url)
    if (pathname.endsWith('/connect')) return { ok: true, text: async () => JSON.stringify({ id: 4, jellyfinUserId: 'viewer' }) }
    const page = Number(searchParams.get('page'))
    pages.push(page)
    return { ok: true, text: async () => JSON.stringify({ totalPages: 2, results: page === 1 ? [
      { id: 1, mediaType: 'movie', title: 'First' }, { id: 2, mediaType: 'tv', name: 'Show' }, { id: 1, mediaType: 'movie', title: 'Duplicate' },
    ] : [{ id: 3, mediaType: 'tv', name: 'Second show' }] }) }
  }
  try {
    start(new Page())
    const page = openCategory({ kind: 'feed', key: 'popular', name: 'Popular', sources: [{ path: '/discover/trending', query: {} }] })
    await until(() => !page.loading)
    assert.equal(page.filters.list.length, 3)
    assert.deepEqual(ids(page.grid.items), ['m1', 'tmdb/tv/2'])
    page.key('right'); page.key('right'); page.key('ok')
    await until(() => !page.loading)
    assert.deepEqual(pages, [1, 2])
    assert.deepEqual(ids(page.grid.items), ['tmdb/tv/2', 'tmdb/tv/3'])
    page.key('left'); page.key('ok')
    assert.deepEqual(ids(page.grid.items), ['m1'])
    page.key('down')
    assert.equal(page.line, page.grid)
  } finally {
    close()
    globalThis.fetch = prior
    art.useClient(null)
  }
})

test('a request influences For you without making a false Because you watched row', async () => {
  const { connectSeerr } = await import('../src/seerrClient.js')
  const { tastePlan } = await import('../src/taste.js')
  const prior = globalThis.fetch
  session('request')
  app.client.authorization = 'test'
  const asked = []
  globalThis.fetch = async (url) => {
    const { pathname } = new URL(url)
    asked.push(pathname)
    const data = pathname.endsWith('/connect') ? { id: 4, jellyfinUserId: 'viewer' } : { results: [
      { id: 6, mediaType: 'movie', title: 'Already requested' },
      { id: 7, mediaType: 'movie', title: 'Recommended' },
      { id: 8, mediaType: 'movie', title: 'Coming soon', releaseDate: '2999-01-01' },
      { id: 9, mediaType: 'movie', title: 'Owned', mediaInfo: { status: 5 } },
    ] }
    return { ok: true, text: async () => JSON.stringify(data) }
  }
  try {
    assert.equal(await connectSeerr(), true)
    tasteRequests([{ media: { tmdbId: 6, mediaType: 'movie' }, createdAt: days(2) }])
    assert.deepEqual(ids(await forYou([])), ['tmdb/movie/7'])
    assert.ok(asked.includes('/bloom/seerr/movie/6/recommendations'))
    assert.ok(!tastePlan([]).some((x) => x.name.startsWith('Because you watched')))
  } finally { globalThis.fetch = prior }
})

test('an account switch during a save cannot overwrite a new user’s local choices', async () => {
  const server = session('old-account'), previous = currentTaste()
  let release
  server.paused = new Promise((done) => { release = done })
  const saving = say(previous, genre('Crime'), true)
  await wait(5)
  const next = session('new-account')
  await say(currentTaste(), genre('Comedy'), true)
  release()
  await saving
  assert.deepEqual(read('taste ' + accountKey(next.account)).choices.liked, [genre('Comedy')])
  assert.equal(read('taste ' + accountKey(server.account)).pending.length, 1)
  assert.equal(next.writes.length, 1)
})

test('opening feedback on an episode uses the show’s categories and restores focus after a vote', async () => {
  const server = session('episode', [])
  const { write } = await import('../src/store.js')
  write('requests off ' + accountKey(server.account), true)
  const calls = []
  app.client.item = async (id) => { calls.push(id); return { Id: id, Type: 'Series', Name: 'The show', Genres: ['Comedy'], LocationType: 'Virtual', ExtraType: 'Other' } }
  start(new Page())
  const page = openTaste({ Id: 'episode', Type: 'Episode', SeriesId: 'series', SeriesName: 'The show' })
  await until(() => page.line)
  assert.deepEqual(calls, ['series'])
  assert.equal(page.line.items[0].Id, 'genre/Comedy')
  page.key('ok')
  top().key('right'); top().key('right'); top().key('right'); top().key('ok')
  await until(() => server.saved.liked.length)
  close()
  assert.equal(page.line.items[0].view.line, 'More like this')
  close()
})

test('a late catalog from before a watched mark cannot restore the watched film to suggestions', async () => {
  session('refresh', [movie(1, 'Crime', true), movie(2)])
  const { client } = app, get = client.get
  let release
  client.get = (path, query) => {
    if (path === '/Items' && !query.isPlayed && !release) return new Promise((done) => { release = done })
    return get(path, query)
  }
  const old = tasteCatalog()
  invalidateTaste()
  assert.deepEqual(ids(await tasteSuggestions()), ['m2'])
  release({ Items: [movie(1), movie(2)] })
  await old
  assert.deepEqual(ids(await tasteSuggestions()), ['m2'])
})
