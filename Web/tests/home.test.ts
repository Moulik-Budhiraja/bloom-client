import { serve, until } from './setup'
import assert from 'node:assert/strict'
import { afterEach, test } from 'node:test'
import { Client } from '../src/api/client'
import { loadHome } from '../src/pages/home'
import { timersRequest } from '../src/pages/livetv'
import { libraries, user } from '../src/state/app'
import { keyFor, store } from '../src/state/pages'
import { settings, usual } from '../src/state/preferences'

const owner = new Client('one', 'ada', 'device')
const movies = { Id: 'movies', CollectionType: 'movies' }, shows = { Id: 'shows', CollectionType: 'tvshows' }
const live = { Id: 'air', CollectionType: 'livetv' }
const before = {
  resume: [{ Id: 'old' }], next: [{ Id: 'already' }], listen: [{ Id: 'song' }],
  recording: [{ Id: 'old recording' }], onNow: [{ Id: 'past', EndDate: '2000-01-01' }, { Id: 'now', EndDate: '2999-01-01' }],
  latest: [{ library: movies, items: [{ Id: 'film' }] }, { library: shows, items: [{ Id: 'series' }] }],
}
const unavailable = () => new Response(null, { status: 503 })
afterEach(() => { libraries.value = []; settings.value = { ...usual }; user.value = null; store.clear() })

test('Live TV refreshes individual recordings and series independently and clears a now empty schedule', async () => {
  const fetch = () => timersRequest.fetch(owner, new AbortController().signal)
  const old = { single: [{ Id: 'prior' }], series: [{ Id: 'repeat' }] }
  store.set(keyFor('timers'), old)
  serve(({ path }) => path === '/LiveTv/Timers' ? { Items: [{ Id: 'upcoming' }, { Id: 'skip', Status: 'Cancelled' }] } : unavailable())
  assert.deepEqual(await fetch(), { single: [{ Id: 'upcoming' }], series: old.series })
  serve(({ path }) => path === '/LiveTv/SeriesTimers' ? { Items: [] } : unavailable())
  assert.deepEqual(await fetch(), { single: old.single, series: [] })
  store.set(keyFor('timers'), { single: [], series: old.series })
  assert.deepEqual(await fetch(), { single: [], series: [] })
  serve(unavailable)
  await assert.rejects(fetch(), /reach the server/)
})

test('a failure in one row preserves the others and uses the last good copy only for that row', async () => {
  libraries.value = [movies, shows, live]
  serve(({ path, query }) => {
    if (path === '/Shows/NextUp') return { Items: [{ Id: 'old' }, { Id: 'next' }] }
    if (path === '/Items' && query.get('parentId') === 'shows') return { Items: [] }
    return unavailable()
  })
  const home = await loadHome(owner, before)
  assert.deepEqual(home.resume, before.resume)
  assert.deepEqual(home.next, [{ Id: 'next' }])
  assert.deepEqual(home.listen, before.listen)
  assert.deepEqual(home.latest, [before.latest[0]])
  assert.deepEqual(home.recording, [])
  assert.deepEqual(home.onNow, [before.onNow[1]])
  assert.deepEqual((await loadHome(owner)).next, [{ Id: 'old' }, { Id: 'next' }])
})

test('disabled rows and excluded libraries stay hidden, including when the server is down', async () => {
  libraries.value = [movies, shows, live]
  user.value = { Id: 'ada', Configuration: { LatestItemsExcludes: ['movies'] } }
  settings.value = { ...usual, homeSections: ['latest'] }
  const asked = serve(unavailable)
  const home = await loadHome(owner, before)
  assert.deepEqual(home, { resume: [], next: [], listen: [], latest: [before.latest[1]], recording: [], onNow: [] })
  assert.deepEqual(asked.map(({ query }) => query.get('parentId')), ['shows'])
  await assert.rejects(loadHome(owner), /reach the server/)
})

test('the first available rows can appear while the server is still working on the others', async () => {
  libraries.value = [movies]
  let finish = () => {}
  const waiting = new Promise<void>((resolve) => { finish = resolve })
  serve(async ({ path }) => {
    if (path === '/Items') { await waiting; return { Items: [{ Id: 'film' }] } }
    return { Items: path === '/Shows/NextUp' ? [{ Id: 'episode' }] : [] }
  })
  const answers: Awaited<ReturnType<typeof loadHome>>[] = []
  const fetched = loadHome(owner, undefined, (value) => answers.push(value))
  await until(() => answers.length > 0)
  finish()
  assert.deepEqual((await fetched).latest, [before.latest[0]])
  assert.deepEqual(answers[0].next, [{ Id: 'episode' }])
  assert.deepEqual(answers[0].latest, [])
})

test('a temporary failure retries only the missing row while Home is active', async () => {
  settings.value = { ...usual, homeSections: ['latest'] }
  libraries.value = [movies, shows]
  let lost = false
  const calls = serve(({ query }) => {
    const id = query.get('parentId')
    if (!lost && id === 'movies') { lost = true; return unavailable() }
    return { Items: [{ Id: id }] }
  })
  const home = await loadHome(owner, undefined, undefined, new AbortController().signal)
  assert.deepEqual(home.latest.map((row) => row.items[0].Id), ['movies', 'shows'])
  assert.deepEqual(calls.map(({ query }) => query.get('parentId')).sort(), ['movies', 'movies', 'shows'])
})

test('favorites keeps unavailable groups for the same account and respects empty results', async () => {
  const { favoritesRequest } = await import('../src/state/requests')
  const artists = { name: 'Artists', items: [{ Id: 'artist' }] }, channels = { name: 'Channels', items: [{ Id: 'channel' }] }
  store.set(owner.accountKey + '/favorites', [artists, channels, { name: 'People', items: [{ Id: 'person' }] }])
  const film = { Id: 'film', Type: 'Movie' }
  serve(({ path }) => path === '/Items' ? { Items: [film] } : path === '/Persons' ? { Items: [] } : unavailable())
  const fetch = (client: Client) => favoritesRequest.fetch(client, new AbortController().signal)
  const movies = { name: 'Movies', items: [film] }
  assert.deepEqual(await fetch(owner), [movies, artists, channels])
  assert.deepEqual(await fetch(new Client('two', 'bob', 'device')), [movies])
})
