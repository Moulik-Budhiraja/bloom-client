import { serve, wait } from './setup'
import assert from 'node:assert/strict'
import { afterEach, test } from 'node:test'
import { Client } from '../src/api/client'
import { listed } from '../src/api/listing'
import { client } from '../src/state/accounts'
import { listingGroups, searchRows, type Group } from '../src/pages/search'
import { activeDownload, downloads } from '../src/state/downloads'
import { downloadParts } from '../src/ui/bar'
import { nextScroll } from '../src/ui/keys'

const movie = { Id: 'mine', Type: 'Movie', Name: 'Roots', ProviderIds: { Tmdb: '1' } }
const novel = { id: 3, mediaType: 'movie', title: 'Roots', posterPath: '/img.jpg' }
const owner = () => client.value = new Client('token', 'me')
afterEach(() => { client.value = null })

test('Everything includes all nine kinds only Jellyfin knows alongside both pages of Seerr, with an owned copy first', async () => {
  const asked = serve(({ path, query }) => {
    if (path === '/bloom/seerr/connect') return { id: 4, jellyfinUserId: 'me' }
    if (path === '/bloom/seerr/search') return { results: query.get('page') === '1' ? [{ ...novel, id: 1 }, novel] : [{ ...novel, mediaType: 'tv', name: 'Roots' }] }
    const kind = path === '/Artists' ? 'MusicArtist' : query.get('includeItemTypes')!
    const item = { Name: 'Roots', Id: kind, Type: kind.split(',')[0] }
    return { Items: kind === 'LiveTvProgram' ? [{ ...item, Id: 'old', EndDate: '2005-01-01' }, { ...item, EndDate: '2099-01-01' }] : [item] }
  })
  let results: Group[] = [], failure
  await searchRows(owner(), 'Roots', true, [movie], new AbortController().signal, (groups, done, issue) => {
    if (done) { results = groups; failure = issue }
  })
  assert.equal(failure, undefined)
  assert.deepEqual(results.map((one) => one.title), ['In your library', 'Movies', 'Shows', 'Episodes', 'Videos', 'Albums', 'Songs', 'Artists', 'Playlists', 'Books', 'On TV', 'Channels'])
  assert.deepEqual(results[0].items, [movie])
  assert.equal(results.find((one) => one.title === 'On TV')!.items.length, 1)
  assert.ok(asked.find((one) => one.query.get('includeItemTypes') === 'LiveTvProgram')?.query.has('minEndDate'))
  assert.equal(asked.filter((one) => one.path === '/bloom/seerr/search').length, 2)
})

test('a failed library row preserves known copies, promotes exact matches and allows retry', async () => {
  serve(({ query }) => {
    if (query.get('includeItemTypes') === 'Movie') return new Response(null, { status: 500 })
    return { Items: query.get('includeItemTypes') === 'Audio' ? [{ Id: 'song', Name: 'Root', Type: 'Audio' }] : [] }
  })
  let result: Group[] = [], failure
  await searchRows(owner(), 'Root', false, [movie], new AbortController().signal, (groups, done, issue) => {
    if (done) { result = groups; failure = issue }
  })
  assert.ok(failure)
  assert.deepEqual(result.map((one) => one.title), ['Songs', 'Movies'])
  assert.deepEqual(result[1].items, [movie])
})

test('abandoning a query stops updates even when one endpoint ignores cancellation', async () => {
  const controller = new AbortController()
  serve(async () => { await wait(20); return { Items: [movie] } })
  let displayed = 0
  const job = searchRows(owner(), 'Root', false, [], controller.signal, () => { displayed++ })
  controller.abort()
  await job
  await wait(30)
  assert.equal(displayed, 0)
})

test('Quick Search groups by the first visible kind, with only exact matches allowed to have no image', () => {
  const results = [novel, { ...novel, mediaType: 'person' }, { ...novel, mediaType: 'tv' },
    { ...novel, id: 11, posterPath: undefined, title: 'Root' }, { ...novel, id: 12, posterPath: undefined }].map((one) => listed(one)!)
  const groups = listingGroups('Roots', results)
  assert.deepEqual(groups.map((one) => one.title), ['Movies', 'Shows', 'People'])
  assert.deepEqual(groups[0].items.map((one) => one.Seerr?.id), [3, 12])
})

test('the scrolling page leaves room for the bar, clamps at both ends and advances one line at a time', () => {
  const move = (key: string, pos = 0) => nextScroll(key, pos, 700, 1800, 52)
  assert.equal(move('PageDown'), 588)
  assert.equal(move('PageUp', 400), 0)
  assert.equal(move('ArrowDown'), 60)
  assert.equal(move('ArrowUp', 75), 15)
  assert.equal(move('End'), 1100)
  assert.equal(move('Home', 500), 0)
  assert.equal(move('PageDown', 1000), 1100)
})

test('the download menu distinguishes queued, active, paused and finished files and estimates time from remaining bytes', () => {
  const entry = { item: movie, file: 'first', total: 100e6, bytes: 40e6, progress: .4, account: 'me', created: 0, complete: false }
  downloads.value = [entry]
  const label = () => downloadParts()[0].entries[0].title
  assert.match(label(), /Queued/)
  activeDownload.value = { file: entry.file, speed: 1e6 }
  assert.match(label(), /40% · 1 MB\/s · 1 min left/)
  downloads.value = [{ ...entry, paused: true }]
  assert.match(label(), /Paused/)
  downloads.value = [{ ...entry, complete: true }]
  assert.equal(label(), 'Nothing is downloading')
  downloads.value = []; activeDownload.value = null
})
