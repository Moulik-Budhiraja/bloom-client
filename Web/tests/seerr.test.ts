import { kept, serve, until, wait } from './setup'
import assert from 'node:assert/strict'
import { beforeEach, test } from 'node:test'
import { Client } from '../src/api/client'
import { client, current } from '../src/state/accounts'
import { choicesFor, connectSeerr, copyInLibrary, decide, decisions, getListing, listed, markFor, pathFor, requestId, requests, requestTitle, searchSeerr, seerrUser, titles, toggleSeerr, type SeerrRequest } from '../src/state/seerr'
import { canPrioritize, groupDownloads, measurements, prioritize, type Transfer } from '../src/state/transfers'
import { poster } from '../src/ui/art'

const me = { id: 6, permissions: 32, jellyfinUserId: 'a-b' }, manager = { ...me, permissions: 16, seesAll: true }
const film = listed({ id: 31, title: 'Film', posterPath: '/poster.jpg' })!
const series = listed({
  id: 31, name: 'Series', mediaType: 'tv', seasons: [0, 1, 2, 3, 4].map((seasonNumber) => ({ seasonNumber })),
  mediaInfo: { seasons: [{ seasonNumber: 1, status: 5 }, { seasonNumber: 1, status: 1 }], requests: [
    { id: 1, status: 1, seasons: [{ seasonNumber: 2 }] }, { id: 2, status: 4, seasons: [{ seasonNumber: 3 }] },
  ] },
})!
const order = { id: 9, media: { tmdbId: 31, mediaType: 'movie' }, status: 1, requestedBy: me }
const part: Transfer = { id: '0'.repeat(32), mediaType: 'movie', tmdbId: 31, stage: 'downloading', size: 1e9, left: 7e8, speed: 12000000, eta: 147, priority: false }
const unauthorized = () => new Response('{}', { status: 401 })
beforeEach(async () => {
  client.value = null
  current.value = null
  kept.clear()
  await connectSeerr()
  client.value = new Client('sign-in', 'ab')
})

test('Seerr shares a connection, verifies the account and leaves Jellyfin signed in on a relay error', async () => {
  let connects = 0, reads = 0
  const seen = serve(({ path }) => {
    if (path.endsWith('/connect')) { connects++; return me }
    if (path.endsWith('/search')) return ++reads <= 2 ? unauthorized() : { results: [film.Seerr, series.Seerr] }
    return unauthorized()
  })
  const result = await Promise.all([searchSeerr('a & b'), searchSeerr('a & b')])
  assert.equal(connects, 2)
  assert.equal(reads, 4)
  assert.deepEqual(result[0].map(pathFor), ['/movie/31', '/tv/31'])
  assert.ok(seen.every((one) => one.headers.Authorization === 'MediaBrowser Token="sign-in"' && !one.query.has('ApiKey')))
  assert.equal(seen.at(-1)?.query.get('query'), 'a & b')
  await assert.rejects(requestTitle(film))
  assert.equal(seen.filter((one) => one.path.endsWith('/request')).length, 1)
  assert.equal(client.value?.token, 'sign-in')
  client.value = new Client('second', 'other')
  assert.equal(await connectSeerr(), false)
  assert.equal(seerrUser.value, null)
})

test('turning off requests is per account and an old reply cannot change another sign-in', async () => {
  const observed = serve(async ({ path }) => {
    if (path.endsWith('/connect')) return me
    if (path.endsWith('/request')) { await wait(30); return order }
    return {}
  })
  assert.equal(await connectSeerr(), true)
  await toggleSeerr(false)
  await assert.rejects(searchSeerr('disabled'))
  assert.equal(observed.length, 2)
  client.value = new Client('token', 'ab', 'device', 'https://other.example', 'other/ab')
  assert.equal(await connectSeerr(), true)
  const sent = requestTitle(film)
  await until(() => observed.some((one) => one.path === 'https://other.example/bloom/seerr/request'))
  client.value = new Client('third', 'ab')
  assert.equal(await connectSeerr(), false)
  await assert.rejects(sent, /account changed/)
  assert.equal(markFor(film), '+')
})

test('only a real library copy of the same kind and TMDB number can be opened', async () => {
  serve(({ path }) => {
    if (path.endsWith('/connect')) return me
    if (path.endsWith('/discover/tv')) return { results: [{ id: 31, name: 'Series' }, { id: 2, name: 'Hidden', adult: true }] }
    if (path.endsWith('/tv/31')) return { id: 32, name: 'Other' }
    if (path === '/Items') return { Items: [
      { Id: 'wrong', Type: 'Movie', ProviderIds: { Tmdb: '31' } },
      { Id: 'wrong', Type: 'Series', ProviderIds: { Tmdb: '32' } },
      { Id: 'wrong', Type: 'Series', ProviderIds: { Tmdb: '31' }, LocationType: 'Virtual' },
      { Id: 'right', Type: 'Series', ProviderIds: { Tmdb: '31' } },
    ] }
  })
  assert.equal(requestId(series), 'tv-31')
  assert.equal((await copyInLibrary(series))?.Id, 'right')
  assert.deepEqual((await titles('/discover/tv')).map(requestId), ['tv-31'])
  await assert.rejects(getListing('tv-31'), /different title/)
  await assert.rejects(getListing('tv-../31'), /Invalid title/)
  assert.equal(poster(film, client.value!, 240)?.url, 'https://image.tmdb.org/t/p/w342/poster.jpg')
  assert.equal(poster(listed({ id: 31, title: 'Title', posterPath: '//site/image' })!, client.value!, 240), null)
})

test('only missing seasons are requested and a second click cannot repeat the write', async () => {
  const calls = serve(({ path }) => path.endsWith('/connect') ? me : { ...order, media: { tmdbId: 31, mediaType: 'tv' } })
  await connectSeerr()
  assert.deepEqual(choicesFor(series.Seerr!, me).map((one) => one.state), ['In your library', 'Requested', 'Failed', null])
  assert.equal(choicesFor(series.Seerr!, { ...me, enableSpecialEpisodes: true })[0].name, 'Specials')
  for (const seasons of [[], [0], [1], [2, 4], [3]]) await assert.rejects(requestTitle(series, seasons))
  const made = await Promise.allSettled([requestTitle(series, [4]), requestTitle(series, [4])])
  assert.equal(made.filter((one) => one.status === 'fulfilled').length, 1)
  assert.deepEqual(calls.slice(1).map((one) => one.body), [{ mediaType: 'tv', mediaId: 31, is4k: false, seasons: [4] }])
  assert.equal(markFor(series), 'Pending')
  assert.equal(markFor(film), '+')
})

test('ordinary accounts only see their own requests and cannot change other requests or priority', async () => {
  const other = { ...order, id: 10, requestedBy: { id: 320 } }
  const calls = serve(({ path }) => path.endsWith('/connect') ? me : { results: [order, other] })
  assert.deepEqual(await requests(), [order])
  assert.deepEqual(await requests(), [order])
  assert.equal(calls.length, 4)
  assert.deepEqual(decisions(order, me), ['cancel'])
  assert.deepEqual(decisions(order, manager), ['approve', 'decline', 'cancel'])
  assert.deepEqual(decisions(other, me), [])
  assert.deepEqual(decisions({ ...order, status: 2 }, me), [])
  await assert.rejects(decide(other, 'approve'))
  await assert.rejects(prioritize(part))
  assert.equal(calls.length, 4)
  await decide(order, 'cancel')
  assert.equal(calls.at(-1)?.method, 'DELETE')
})

test('managers can answer requests and set priority only for eligible downloads', async () => {
  const calls = serve(({ path }) => path.endsWith('/connect') ? manager : {})
  await connectSeerr()
  await decide(order, 'approve')
  await decide({ ...order, status: 4 }, 'retry')
  await prioritize(part)
  await prioritize({ ...part, priority: true })
  assert.deepEqual(calls.slice(1).map((one) => [one.method, one.path]), [
    ['POST', '/bloom/seerr/request/9/approve'], ['POST', '/bloom/seerr/request/9/retry'],
    ['PUT', '/bloom/transfers/' + part.id + '/priority/1'], ['PUT', '/bloom/transfers/' + part.id + '/priority/0'],
  ])
  assert.equal(canPrioritize({ ...part, id: '../other' }), false)
  assert.equal(canPrioritize({ ...part, stage: 'paused' }), false)
  assert.equal(canPrioritize({ ...part, priority: undefined }), false)
})

test('the companion supersedes repeated episode totals without losing waiting seasons', () => {
  const pack = { downloadId: 'pack', size: 1000, sizeLeft: 250 }
  const show: SeerrRequest = { ...order, id: 10, status: 2, seasons: [{ seasonNumber: 3 }], media: { mediaType: 'tv', tmdbId: 31, downloadStatus: [1, 2].map((episodeNumber) => ({ ...pack, episode: { episodeNumber, seasonNumber: 3 } })) } }
  const first = groupDownloads([show], [], [part, part])
  assert.equal(first.active.length, 2)
  assert.equal(first.active[0].parts.length, 1)
  assert.equal(first.active[0].parts[0].episodes?.length, 2)
  assert.equal(first.active[1].parts.length, 1)
  const done = groupDownloads([show], [], [{ ...part, stage: 'ready', mediaType: 'tv' }])
  assert.equal(done.active.length, 0)
  assert.deepEqual(done.added, ['/tv/31'])
  assert.deepEqual(done.waiting[0].orders, [show])
  const importing = { ...part, stage: 'importing' as const, mediaType: 'tv' }
  assert.deepEqual(groupDownloads([show], [], [importing]).active[0].parts, [importing])
  assert.equal(measurements(importing).rate, '12 MB/s · 3 min left')
  assert.equal(measurements({ ...part, stage: 'scanning' }).track, null)
  assert.equal(measurements({ ...part, stage: 'paused' }).rate, '')
  assert.equal(measurements({ ...part, speed: 0 }).rate, '0 KB/s')
})

test('only a manager with the whole library can confirm a missing title or stop a specific movie download', async () => {
  const media = { ...order.media, id: 54, status: 3, serviceId: 0 }
  const active = { ...order, status: 2, media }
  const stale = listed({ ...film.Seerr!, mediaInfo: { ...media, status: 5, jellyfinMediaId: 'f'.repeat(32) } })!
  const calls = serve(({ path }) => {
    if (path.endsWith('/connect')) return manager
    if (path === '/Items') return { Items: [] }
    if (path.startsWith('/Items/')) return new Response('', { status: 404 })
    return path.endsWith('/again') ? order : {}
  })
  await connectSeerr()
  assert.equal(await copyInLibrary(stale), null)
  assert.deepEqual(decisions(active, manager), ['stop', 'cancel'])
  assert.deepEqual(decisions(active, { ...manager, seesAll: false }), ['cancel'])
  for (const extra of [{ status4k: 3 }, { mediaType: 'tv' }, { serviceId: undefined }]) await assert.rejects(decide({ ...active, media: { ...media, ...extra } }, 'stop'))
  await assert.rejects(decide({ ...active, is4k: true }, 'stop'))
  await decide(active, 'stop')
  await requestTitle(stale, undefined, true)
  const confirmation = { confirm: true, mediaType: 'movie', mediaId: 31, recordId: 54 }
  assert.deepEqual(calls.slice(-2).map((one) => [one.method, one.path, one.body]), [
    ['POST', '/bloom/seerr/request/9/stop', confirmation],
    ['POST', '/bloom/seerr/request/again', { ...confirmation, is4k: false }],
  ])
})

test('a restricted account sees only approved seasons, excluding packs shared across seasons', () => {
  const pack = { downloadId: 'pack', size: 1000, sizeLeft: 300 }
  const downloadStatus = [1, 2].map((seasonNumber) => ({ ...pack, episode: { seasonNumber, episodeNumber: 1 } }))
  const approved = { ...order, status: 2, seasons: [{ seasonNumber: 1 }], media: { tmdbId: 31, mediaType: 'tv', downloadStatus } }
  const second = { ...approved, id: 10, seasons: [{ seasonNumber: 2 }] }
  assert.equal(groupDownloads([approved, { ...second, status: 1 }], [], []).active.length, 0)
  assert.equal(groupDownloads([approved, second], [], []).active.length, 1)
  assert.equal(groupDownloads([approved], [], [], true).active.length, 1)
})

test('whole-show requests omit specials and reject incomplete, duplicate or invalid selections', async () => {
  const calls = serve(({ path }) => path.endsWith('/connect') ? { ...me, partialRequestsEnabled: false } : { ...order, media: { mediaType: 'tv', tmdbId: 31 } })
  await connectSeerr()
  const item = listed({ ...series.Seerr!, mediaInfo: undefined })!
  for (const choices of [[1], [1, 2, 3, 4, 4], [0, 1, 2, 3, 4]]) await assert.rejects(requestTitle(item, choices))
  await requestTitle(item, [1, 2, 3, 4])
  assert.equal(calls.length, 2)
})

test('card actions use fresh status, offer confirmed cancellation and omit cross-account privileges', async () => {
  const { requestActions, seerrPage } = await import('../src/state/request-actions')
  const { notice } = await import('../src/state/app')
  const calls = serve(({ path, method }) => path.endsWith('/connect') ? { ...me, applicationUrl: 'https://requests.example/sub/' }
    : method === 'DELETE' ? {} : { results: [order] })
  await connectSeerr()
  assert.deepEqual(requestActions(film, false).map((one) => one.title), ['Request', 'Open in Seerr'])
  assert.deepEqual(requestActions(series, false).map((one) => one.title), ['Request seasons…', 'Open in Seerr'])
  assert.equal(seerrPage(film, seerrUser.peek()?.applicationUrl), 'https://requests.example/sub/movie/31')
  for (const invalid of ['javascript:alert(1)', 'https://user:pass@requests.example', 'https://example/?secret=abc', 'http://insecure.test']) assert.equal(seerrPage(film, invalid), undefined)
  await requests()
  const actions = requestActions(film, false)
  assert.deepEqual(actions.map((one) => one.title), ['Cancel request', 'Open in Seerr'])
  actions[0].run?.()
  const confirm = notice.value!.answers[0]
  assert.equal(calls.length, 4)
  client.value = new Client('new', 'ab')
  await confirm.run()
  assert.equal(calls.length, 4)
  assert.deepEqual(requestActions(film, false), [])
})

test('a mixed season request keeps progress ahead of finished, failed and pending seasons', async () => {
  const { requestStatus, arrived } = await import('../src/state/request-actions')
  const early = { ...order, type: 'tv', status: 5, media: { mediaType: 'tv', tmdbId: 31, status: 5 } }
  const now = Date.parse('2027-01-01T12:00:00Z')
  const status = { downloadId: 'season', size: 100, sizeLeft: 40, estimatedCompletionTime: new Date(now + 120000).toISOString() }
  const downloading = { ...early, id: 14, status: 2, media: { ...early.media, status: 3, downloadStatus: [status, status] } }
  const failed = { ...early, id: 13, status: 4 }
  serve(({ path }) => path.endsWith('/connect') ? manager : { results: [early, failed, downloading] })
  await requests()
  assert.equal(markFor(series), '60%')
  assert.equal(requestStatus(series, markFor(series), now), '60%, 2 min left')
  assert.equal(requestStatus(series, '100%', now), 'Adding to library')
  assert.deepEqual(arrived([downloading], [downloading], me.id), [])
  assert.deepEqual(arrived([downloading], [{ ...downloading, status: 4 }], me.id), [])
  assert.deepEqual(arrived([downloading], [{ ...downloading, status: 5 }], me.id), [downloading])
  assert.deepEqual(arrived([downloading], [], 12), [])
  await decide(downloading, 'cancel')
  assert.equal(markFor(series), 'Failed')
})

test('home release dates override theatrical openings for a requested movie', async () => {
  const { requestStatus } = await import('../src/state/request-actions')
  const item = listed({ ...film.Seerr!, releaseDate: '2026-12-01', releases: { results: [{ iso_3166_1: 'US', release_dates: [
    { type: 3, release_date: '2026-12-01' }, { type: 5, release_date: '2027-03-12' }, { type: 4, release_date: '2027-02-12' },
  ] }] } })!
  assert.match(requestStatus(item, 'Requested', Date.parse('2027-01-01')), /February/)
  assert.equal(requestStatus(item, 'Requested', Date.parse('2027-05-01')), 'Requested')
})

test('owned shows offer more seasons in both menus even when only the catalog has the TMDB number', async () => {
  const { actionsFor } = await import('../src/state/app')
  const { tasteCatalog } = await import('../src/state/taste')
  const { picking, finishSeasons } = await import('../src/state/request-actions')
  const card = { Id: 'show', Type: 'Series', Name: 'Show' }
  const item = { ...card, ProviderIds: { Tmdb: '31' } }
  const calls = serve(({ path }) => path.endsWith('/connect') ? me : path === '/Items' ? { Items: [item] } : series.Seerr)
  await connectSeerr()
  const action = (one: typeof card, onPage = false) => actionsFor(one, { onPage }).find((a) => a.title === 'Request more seasons…')
  assert.ok(action(item))
  assert.ok(action(item, true))
  assert.equal(action(card), undefined)
  await tasteCatalog(client.value!)
  assert.ok(action(card, true))
  assert.equal(action({ ...card, Id: 'wrong' }), undefined)
  action(card)?.run?.()
  await until(() => !!picking.value)
  assert.equal(picking.peek()?.item.Id, 'tmdb/tv/31')
  assert.equal(calls.at(-1)?.path, '/bloom/seerr/tv/31')
  finishSeasons()
  await toggleSeerr(false)
  assert.equal(action(item), undefined)
})

test('arrivals survive lookup failures and delayed library scans without repeating a verified arrival', async (t) => {
  const { followRequests } = await import('../src/state/request-actions')
  const { notice, dismissNotice } = await import('../src/state/app')
  const { revision } = await import('../src/state/pages')
  const open = [31, 32, 33, 34].map((id) => ({ ...order, id, media: { ...order.media, tmdbId: id } }))
  let poll = 0
  const listings: number[] = [], copies: number[] = []
  serve(({ path, query }) => {
    if (path.endsWith('/connect')) return me
    if (path.endsWith('/request')) {
      const filter = query.get('filter')
      if (filter === 'unavailable') return { results: poll === 1 ? open : [] }
      return { results: poll > 1 && filter === 'available' ? [{ ...open[0], status: 5 }] : [] }
    }
    if (path.includes('/movie/')) {
      const id = Number(path.split('/').at(-1))
      listings.push(id)
      if (id === 31 && poll === 2) return new Response('{}', { status: 500 })
      // A removed request without an available listing should stop here.
      return { id, title: 'Film ' + id, mediaInfo: { status: id === 34 ? 1 : 5 } }
    }
    if (path === '/Items' && query.has('anyProviderIdEquals')) {
      const id = Number(query.get('anyProviderIdEquals')!.split('.')[1])
      copies.push(id)
      if (id === 31 && poll === 3) return { Items: [] }
      if (id === 31 && poll === 4) return { Items: [{ Id: 'placeholder', Type: 'Movie', LocationType: 'Virtual', ProviderIds: { Tmdb: '31' } }] }
      if (id === 32 && poll === 2) return new Response(null, { status: 500 })
      return { Items: [{ Id: String(id), Type: 'Movie', ProviderIds: { Tmdb: String(id) } }] }
    }
    return { Items: [] }
  })
  await connectSeerr()
  Object.defineProperty(navigator, 'onLine', { configurable: true, value: true })
  t.mock.timers.enable({ apis: ['setTimeout'] })
  dismissNotice()
  const stop = followRequests()
  const advance = async (ms: number) => {
    poll++
    t.mock.timers.tick(ms)
    await new Promise<void>((done) => setImmediate(done))
  }
  try {
    await advance(1000)
    await advance(60000)
    assert.deepEqual(listings, [31, 32, 33, 34])
    assert.equal(notice.peek()?.text, 'Film 33 is in your library now.')
    dismissNotice()
    await advance(60000)
    assert.deepEqual(listings, [31, 32, 33, 34, 31, 32])
    assert.deepEqual(copies, [32, 33, 31, 32])
    assert.equal(notice.peek()?.text, 'Film 32 is in your library now.')
    dismissNotice()
    await advance(60000)
    assert.deepEqual(copies, [32, 33, 31, 32, 31])
    assert.equal(notice.peek(), null)
    const before = revision.peek()
    await advance(60000)
    assert.equal(notice.peek()?.text, 'Film 31 is in your library now.')
    await advance(300000)
    assert.equal(revision.peek(), before + 1)
    assert.deepEqual(listings, [31, 32, 33, 34, 31, 32, 31, 31])
    assert.deepEqual(copies, [32, 33, 31, 32, 31, 31])
  } finally { stop(); dismissNotice(); Reflect.deleteProperty(navigator, 'onLine') }
})
