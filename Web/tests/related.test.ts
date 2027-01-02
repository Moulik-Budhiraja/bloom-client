import { serve } from './setup'
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { Client } from '../src/api/client'
import { listed, pathFor } from '../src/api/listing'
import { client } from '../src/state/accounts'
import { outsideCollection, rankedRelated, related } from '../src/state/related'
import { connectSeerr } from '../src/state/seerr'

const title = (id: number, name: string) => ({ id, name, mediaType: 'movie', voteCount: 2000, voteAverage: 7, posterPath: '/film.jpg', releaseDate: '2010-01-01', genreIds: [80], originalLanguage: 'en' })
const seed = listed(title(1, 'The Job'))!
const part = listed(title(2, 'The Job 2'))!
const library = Array.from({ length: 6 }, (_, i) => ({ Id: 'own' + i, Type: 'Movie', Name: 'Own ' + (10 + i), ProviderIds: { Tmdb: String(10 + i) }, Genres: ['Crime'], Tags: ['heist'] }))

test('More like this blends the two catalogs and opens each title once, preferring a library copy', () => {
  const others = [...Array.from({ length: 14 }, (_, i) => listed({ ...title(30 + i, 'Elsewhere ' + (i + 30)), mediaInfo: { status: i === 1 ? 6 : 1 } })!), listed(title(10, 'Own 10'))!, seed]
  const picks = rankedRelated(seed, library, others, [part], [{ name: 'heist', total: 300, titles: others }])
  assert.equal(picks.length, 20)
  assert.equal(new Set(picks.map(pathFor)).size, 20)
  assert.ok(!picks.includes(seed) && picks.includes(part))
  assert.ok(picks.includes(library[0]))
  assert.ok(picks.slice(0, 10).filter((one) => one.Seerr).length >= 2)
  assert.ok(picks.slice(0, 10).filter((one) => !one.Seerr).length >= 2)
  assert.deepEqual(outsideCollection(seed, [seed, part], [part, seed, library[0]]), [library[0]])
})

test('unrelated sequels collapse, blocked or unillustrated listings and the other media type stay out', () => {
  const mixed = [listed(title(8, 'Stakes II'))!, listed(title(9, 'Stakes III'))!,
    listed({ ...title(10, 'Missing'), posterPath: undefined })!, listed({ ...title(11, 'Blocked'), mediaInfo: { status: 6 } })!,
    listed({ ...title(12, 'Show'), mediaType: 'tv' })!]
  assert.deepEqual(rankedRelated(seed, [], mixed, [], []), mixed.slice(0, 1))
})

test('both pages, collection and shared keywords supply titles, with subject lookups reused per account', async () => {
  const before = client.peek()
  const account = new Client('token', 'me')
  client.value = account
  const seen = serve(({ path, query }) => {
    if (path === '/bloom/seerr/connect') return { id: 6, jellyfinUserId: 'me' }
    if (path === '/bloom/seerr/movie/1/recommendations') return { results: query.get('page') === '2' ? [title(41, 'Crew')] : [title(40, 'The Bank')] }
    if (path === '/bloom/seerr/discover/movies') return { results: [title(45, 'The Booth')], totalResults: 120 }
    if (path === '/bloom/seerr/collection/20') return { parts: [{ ...title(2, 'The Job 2'), releaseDate: '2019-01-01' }, title(1, 'The Job')] }
    if (path === '/Items') return { Items: library }
    throw Error(path)
  })
  try {
    const movie = listed({ ...seed.Seerr!, keywords: [{ id: 21, name: 'heist' }], collection: { id: 20, name: 'The Jobs' } })!
    const { parts, items } = await related(account, movie)
    assert.deepEqual(parts.map(pathFor), ['/movie/1', '/movie/2'])
    for (const number of [40, 41, 45]) assert.ok(items.some((one) => pathFor(one) === '/movie/' + number))
    await related(account, movie)
    assert.equal(seen.filter((one) => one.query.get('keywords') === '21').length, 1)
  } finally { client.value = before; await connectSeerr() }
})
