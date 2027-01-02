import { serve, type Asked } from './setup'
import assert from 'node:assert/strict'
import { afterEach, test } from 'node:test'
import { Client } from '../src/api/client'
import { listed } from '../src/api/listing'
import type { Item } from '../src/api/types'
import { everything, matching, rememberResult } from '../src/pages/search'
import { client } from '../src/state/accounts'
import { actionsFor } from '../src/state/app'
import { feeds, type Category } from '../src/state/categories'
import { Discovery, together } from '../src/state/discovery'
import { memory } from '../src/state/remembered'
import { requestFor } from '../src/state/requests'
import { hashOf, parse, routeOf, type Route } from '../src/state/router'
import { connectSeerr, toggleSeerr } from '../src/state/seerr'

const film: Item = { Id: 'a'.repeat(32), Type: 'Movie', Name: 'Amélie', Genres: ['Comedy'], ProviderIds: { Tmdb: '7', TmdbCollection: '11' } }
const title = (id: number, mediaType = 'movie') => ({ id, mediaType, name: 'Title ' + id, posterPath: '/p.jpg' })
const movie = listed(title(7))!, show = listed(title(7, 'tv'))!, person = listed({ ...title(7, 'person'), profilePath: '/profile.jpg' })!
const genre: Category = { kind: 'genre', key: 'Comedy', name: 'Comedy' }
let count = 0
async function start(answer: (request: Asked) => unknown) {
  const owner = client.value = new Client('token', 'me', 'browser', '', 'session-' + (++count))
  serve((asked) => {
    if (asked.path === '/bloom/seerr/connect') return { id: 1, jellyfinUserId: 'me' }
    if (asked.path === '/Items') return { Items: [film] }
    if (asked.path.startsWith('/DisplayPreferences/')) return {}
    return answer(asked)
  })
  assert.ok(await connectSeerr())
  return owner
}
afterEach(() => { client.value = null })

test('the category, request, taste and both download pages survive reload and refuse arbitrary relay paths', () => {
  const routes: Route[] = [{ page: 'category', category: genre }, { page: 'category', category: feeds.forYou }, { page: 'downloads' }, { page: 'transfers' }, { page: 'taste' }]
  for (const item of [movie, show, person]) routes.push(routeOf(item)!)
  for (const route of routes) assert.deepEqual(parse(hashOf(route)), route)
  for (const path of ['#/request/7', '#/request/movie--1', '#/request/%2Frequest', '#/category/because?key=../request&name=film']) assert.deepEqual(parse(path), { page: 'home' })
  assert.equal(routeOf({ Type: 'Taste', Id: 'taste/x' }), null)
})

test('search ranks across kinds and resolves only the same kind and provider, even under a translated name', () => {
  const local = [film, { Id: 'b', Name: 'The Adventure' }, { Id: 'c', Name: 'Adventure Club' }]
  assert.deepEqual(matching('adventure', local).map((one) => one.Id), ['c', 'b'])
  assert.deepEqual(matching('Amelie', local), [film])
  assert.deepEqual(everything('Title', local, [movie, show, person, show]), [
    { title: 'In your library', items: [film] }, { title: 'Shows', items: [show] }, { title: 'People', items: [person] },
  ])
  assert.deepEqual(together([film, show], [movie, person]), [film, show, person])
})

test('no Jellyfin playback, delete, download, selection, prefetch or invalid recent IDs for missing titles', () => {
  assert.equal(requestFor(show), null)
  assert.deepEqual(actionsFor({ ...show, CanDelete: true }).map((one) => one.title), ['Details', 'Not interested'])
  rememberResult(show, 'A show')
  assert.deepEqual(memory.value.recent[0], { words: 'A show' })
  rememberResult(film, 'A show')
  assert.equal(memory.peek().recent[0].item, film.Id)
  assert.equal(memory.value.recent.length, 1)
})

test('a failed page retries at the same offset and a duplicate on the following page is skipped', async () => {
  let retry = true
  const visits: string[] = []
  const owner = await start(({ path, query }) => {
    assert.equal(path, '/bloom/seerr/discover/trending')
    const page = query.get('page')!
    visits.push(page)
    if (retry) { retry = false; return new Response(null, { status: 503 }) }
    return { results: [title(7), title(7, 'tv'), title(7 + Number(page))], totalPages: 2 }
  })
  const feed = new Discovery(owner, feeds.popular, 'Movies')
  await assert.rejects(feed.next())
  assert.deepEqual((await feed.next()).map((item) => item.Id), [film.Id, 'tmdb/movie/8'])
  assert.deepEqual((await feed.next()).map((item) => item.Id), ['tmdb/movie/9'])
  assert.ok(feed.done)
  assert.deepEqual(await feed.next(), [])
  assert.deepEqual(visits, ['1', '1', '2'])
})

test('a missing collection row excludes what is owned, pending, or already present in another part', async () => {
  const owner = await start(({ path }) => {
    assert.equal(path, '/bloom/seerr/collection/11')
    return { parts: [title(7), title(8), title(8), { ...title(9), mediaInfo: { status: 3 } }] }
  })
  const feed = new Discovery(owner, feeds.missing)
  assert.deepEqual((await feed.next()).map((item) => item.Id), ['tmdb/movie/8'])
  assert.ok(feed.done)
})

test('when Seerr is off or unavailable local categories still open and pages never cross accounts', async () => {
  const owner = await start(() => new Response(null, { status: 503 }))
  assert.deepEqual(await new Discovery(owner, genre).next(), [film])
  await toggleSeerr(false)
  assert.deepEqual(await new Discovery(owner, genre).next(), [film])
  client.value = new Client('another', 'me', 'browser', 'https://other.example')
  await assert.rejects(new Discovery(owner, genre).next(), /account changed/)
})
