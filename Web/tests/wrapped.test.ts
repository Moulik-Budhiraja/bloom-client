import { serve } from './setup'
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { Client } from '../src/api/client'
import { TICKS, type Item } from '../src/api/types'
import { loadWrapped } from '../src/state/wrapped'

const played = (Id: string, LastPlayedDate = '2023-05-15T12:00:00Z', item: Partial<Item> = {}): Item => ({
  Id, Type: 'Movie', Name: Id, RunTimeTicks: 60 * TICKS, UserData: { Played: true, PlayCount: 40, LastPlayedDate }, ...item,
})
const read = (user = 'one', signal = new AbortController().signal) => loadWrapped(new Client('token-' + user, user), signal)

test('Wrapped reads the whole watched list for just this account and counts each title once', async () => {
  const movies = Array.from({ length: 501 }, (_, i) => played(String(i)))
  const list = [...movies, movies[0], played('old', '2021-10-15T00:00:00Z')]
  const asked = serve(({ query }) => {
    const start = Number(query.get('startIndex'))
    const items = query.get('userId') === 'one' ? list : []
    return { Items: items.slice(start, start + Number(query.get('limit'))), TotalRecordCount: items.length }
  })
  const years = await read()
  assert.deepEqual(years.map(({ year, movies, minutes }) => [year, movies, minutes]), [[2023, 501, 501], [2021, 1, 1]])
  assert.deepEqual(await read('two'), [])
  assert.deepEqual(asked.map(({ path, query, headers }) => [path, query.get('userId'), headers.Authorization, query.get('startIndex')]), [
    ['/Items', 'one', 'MediaBrowser Token="token-one"', '0'], ['/Items', 'one', 'MediaBrowser Token="token-one"', '500'],
    ['/Items', 'two', 'MediaBrowser Token="token-two"', '0'],
  ])
  for (const { query } of asked) {
    assert.equal(query.get('isPlayed'), 'true')
    assert.equal(query.get('recursive'), 'true')
    assert.equal(query.get('includeItemTypes'), 'Movie,Episode')
    assert.equal(query.get('collapseBoxSetItems'), 'false')
    assert.equal(query.get('fields'), 'Genres')
    assert.equal(query.get('enableImageTypes'), 'Primary')
  }
})

test('rankings use series IDs, episode counts and known runtimes, with stable ties and no double-counted genres', async () => {
  const episode = (id: string, series?: string, tag?: string) => played(id, '2023-03-10T12:00:00Z', {
    Type: 'Episode', SeriesId: series, SeriesName: series === 'x' ? 'Zed' : 'Echo', SeriesPrimaryImageTag: tag, RunTimeTicks: 20 * TICKS,
  })
  const Items = [
    episode('1', 'x'), episode('2', 'x', 'poster'), episode('3', 'c'), episode('4', 'b'), episode('5', 'a'), episode('6'),
    played('C', undefined, { Genres: ['Action', 'Action', ' Action '] }), played('B', undefined, { Genres: ['Drama'] }),
    played('A', undefined, { Genres: ['Drama'] }), played('D', undefined, { RunTimeTicks: 150 * TICKS }),
    played('F', undefined, { RunTimeTicks: undefined }), played('G', undefined, { RunTimeTicks: -10 * TICKS }),
  ]
  serve(() => ({ Items, TotalRecordCount: Items.length }))
  const [result] = await read()
  assert.deepEqual(result.shows.map(({ item, count }) => [item.Id, count]), [['x', 2], ['a', 1], ['b', 1]])
  assert.deepEqual(result.shows[0].item, { Id: 'x', Name: 'Zed', Type: 'Series', ImageTags: { Primary: 'poster' } })
  assert.deepEqual(result.films.map((film) => film.Id), ['D', 'A', 'B'])
  assert.equal(result.genre, 'Drama')
  assert.deepEqual([result.minutes, result.movies, result.episodes, result.month], [8, 6, 6, 'March'])
})

test('the last play uses the local calendar, even for UTC dates without a zone', async () => {
  const stamp = '2022-01-01T00:01:00.1234567'
  const Items = [
    played('yes', stamp), played('also', '2021-12-31T22:01:00-02:00'),
    played('unplayed', undefined, { UserData: { Played: false, LastPlayedDate: stamp } }),
    played('undated', undefined, { UserData: { Played: true } }), played('wrong', '2022-02-30T12:00:00Z'),
    played('missing', '0001-01-01T00:00:00Z'), played('bad', 'bad'), played('future', '9999-08-20T00:00:00Z'),
    played('music', stamp, { Type: 'Audio' }),
  ]
  serve(() => ({ Items, TotalRecordCount: Items.length }))
  const local = new Date(Date.UTC(2022, 0, 1, 0, 1))
  assert.deepEqual((await read()).map(({ year, month, movies }) => [year, month, movies]), [[local.getFullYear(), local.getMonth() ? 'December' : 'January', 2]])
})

test('short pages continue to the reported end or an empty page if the server omits the total', async () => {
  for (const total of [2, undefined]) {
    const asked = serve(({ query }) => {
      const start = Number(query.get('startIndex'))
      return { Items: start < 2 ? [played(String(start))] : [], TotalRecordCount: total }
    })
    assert.equal((await read())[0].movies, 2)
    assert.equal(asked.length, total ? 2 : 3)
  }
})

test('a failed, stuck, incomplete or cancelled fetch cannot show a partial year', async () => {
  for (const next of [{ Items: [played('one')] }, { Items: [] }, { Items: [], TotalRecordCount: 3 }, new Response(null, { status: 500 })]) {
    const asked = serve(({ query }) => query.get('startIndex') === '0' ? { Items: [played('one')], TotalRecordCount: 3 } : next)
    await assert.rejects(read())
    assert.equal(asked.length, 2)
  }
  const stop = new AbortController()
  const asked = serve(() => { stop.abort(); return { Items: [played('one')], TotalRecordCount: 1 } })
  await assert.rejects(read('one', stop.signal), { name: 'AbortError' })
  await assert.rejects(read('one', stop.signal), { name: 'AbortError' })
  assert.equal(asked.length, 1)
})
