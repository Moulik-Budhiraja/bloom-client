import test from 'node:test'
import assert from 'node:assert/strict'
import { wait } from './setup.mjs'
const { app, close, open, start, top, useAccount } = await import('../src/app.js')
const { Client, TICKS } = await import('../src/api.js')
const { Page } = await import('../src/ui.js')
const { SettingsPage } = await import('../src/settings.js')
const { TitlePage } = await import('../src/title.js')
const { WrappedPage, loadWrapped } = await import('../src/wrapped.js')

const account = { base: 'http://server', user: 'one', token: 'a', userName: 'Jo', version: '12.1.0' }
const movie = (Id, LastPlayedDate = '2024-04-15T12:00:00Z', extras) => ({
  Id, Type: 'Movie', Name: Id, RunTimeTicks: 60 * TICKS, ImageTags: { Primary: 'p' },
  UserData: { Played: true, LastPlayedDate, PlayCount: 35 }, ...extras,
})
const episode = (id, show) => movie(id, '2024-02-02T12:00:00Z', { Type: 'Episode', SeriesName: show, SeriesId: show, SeriesPrimaryImageTag: 'p' })
const load = (watched) => loadWrapped({ watched }, () => true)
const words = (el) => (el.words || '') + el.children.map(words).join('')
const until = async (ready) => { for (let i = 0; i < 200 && !ready(); i++) await wait(5); assert.ok(ready()) }
const press = (...keys) => keys.forEach((key) => top().key(key))

function begin(t, watched) {
  globalThis.fetch = async (url) => ({ ok: true, text: async () => JSON.stringify(url.endsWith('/Items/D?userId=one') ? movie('D') : { Items: [], TotalRecordCount: 0 }) })
  useAccount(account)
  app.client.watched = watched
  start(new Page())
  t.after(() => { start(new Page()); useAccount(null) })
}

test('Wrapped asks only for this account’s watched films and episodes and counts the whole list once', async () => {
  const items = Array.from({ length: 501 }, (_, i) => movie(String(i)))
  items.push(items[0], movie('old', '2022-06-15T12:00:00.1234567'))
  const asked = []
  globalThis.fetch = async (url, { headers }) => {
    const query = new URL(url).searchParams, start = Number(query.get('startIndex'))
    asked.push([headers.Authorization, query.get('userId'), start])
    assert.equal(query.get('includeItemTypes'), 'Movie,Episode')
    assert.equal(query.get('isPlayed'), 'true')
    assert.equal(query.get('fields'), 'Genres')
    assert.equal(query.get('recursive'), 'true')
    const all = query.get('userId') === 'one' ? items : []
    return { ok: true, text: async () => JSON.stringify({ Items: all.slice(start, start + Number(query.get('limit'))), TotalRecordCount: all.length }) }
  }
  const years = await loadWrapped(new Client(account), () => true)
  assert.deepEqual(years.map((x) => [x.year, x.movies, x.minutes]), [[2024, 501, 501], [2022, 1, 1]])
  assert.deepEqual(await loadWrapped(new Client({ ...account, user: 'two', token: 'b' }), () => true), [])
  assert.deepEqual(asked, [['MediaBrowser Token="a"', 'one', 0], ['MediaBrowser Token="a"', 'one', 500], ['MediaBrowser Token="b"', 'two', 0]])
})

test('Wrapped ignores undated and invalid items, counts genres once, and breaks ties consistently', async () => {
  const items = [
    episode('a', 'Echo'), episode('b', 'Echo'), episode('c', 'Alpha'), episode('d', 'Beta'), episode('e', 'Omega'), episode('f'),
    movie('A', undefined, { Genres: ['Action', ' Action'] }), movie('B', undefined, { Genres: ['Drama'] }), movie('C', undefined, { Genres: ['Drama'] }),
    movie('D', undefined, { RunTimeTicks: 100 * TICKS }), movie('unknown', undefined, { RunTimeTicks: null }),
    movie('no', undefined, { UserData: { Played: false, LastPlayedDate: '2024-05-15T00:00:00Z' } }), movie('bad', '2024-02-30T00:00:00Z'),
    movie('never', '0001-01-01T00:00:00Z'), movie('missing', null), movie('future', '9999-09-01T00:00:00Z'), movie('song', undefined, { Type: 'Audio' }),
  ]
  // A server without totals might send fewer than requested each time.
  const years = await load(async (start) => ({ Items: items.slice(start, start + 2) }))
  assert.equal(years.length, 1)
  const [year] = years
  assert.deepEqual([year.movies, year.episodes, year.month, year.genre, year.minutes], [5, 6, 'February', 'Drama', 11])
  assert.deepEqual(year.shows.map(({ item, count }) => [item.Name, count]), [['Echo', 2], ['Alpha', 1], ['Beta', 1]])
  assert.deepEqual(year.films.map((x) => x.Id), ['D', 'A', 'B'])
  const [newYear] = await load(async () => ({ Items: [movie('Edge', '2023-01-01T00:01:00.1234567')], TotalRecordCount: 1 }))
  assert.equal(newYear.year, new Date('2023-01-01T00:01:00Z').getFullYear())
})

test('incomplete or repeating pages never yield a partial recap', async () => {
  for (const next of [[], [movie('x')]]) await assert.rejects(load(async (start) => start ? { Items: next } : { Items: [movie('x')], TotalRecordCount: 3 }))
})

test('the remote opens Wrapped from Account, changes years, and returns from a film with the same year and focus', async (t) => {
  const Items = [movie('D'), episode('A', 'Alpha'), episode('B', 'Alpha'), movie('Earlier', '2021-03-15T00:00:00Z')]
  begin(t, async () => ({ Items, TotalRecordCount: Items.length }))
  const settings = open(new SettingsPage())
  press('right', 'right', 'right', 'right', 'right', 'down', 'ok')
  const page = top()
  assert.ok(page instanceof WrappedPage)
  await until(() => page.line)
  assert.match(words(page.el), /Jo’s Wrapped/)
  assert.match(words(page.el), /1 movie2 episodes3m combined runtime/)
  assert.equal(page.selected.year, 2024)
  press('right')
  assert.equal(page.selected.year, 2021)
  assert.doesNotMatch(words(page.el), /Alpha/)
  assert.match(words(page.el), /Earlier/)
  press('left', 'ok', 'right', 'ok')
  assert.ok(top() instanceof TitlePage)
  close()
  assert.equal(top(), page)
  assert.equal(page.selected.year, 2024)
  assert.match(words(page.line.list[page.line.at].el), /D1m/)
  close()
  assert.equal(top(), settings)
})

test('retry can return an empty year list and Back closes it', async (t) => {
  let first = true
  begin(t, async () => { if (first) { first = false; throw Error('failed') } return { Items: [] } })
  const page = open(new WrappedPage())
  await until(() => page.line)
  assert.match(words(page.el), /Try again/)
  press('ok')
  await until(() => page.line)
  assert.match(words(page.el), /No watched movies/)
  press('ok')
  assert.notEqual(top(), page)
})

test('leaving or changing accounts during a request drops its answer and stops pagination', async (t) => {
  let finish, calls = 0
  begin(t, () => { calls++; return new Promise((resolve) => { finish = resolve }) })
  for (const leave of [close, () => useAccount({ ...account, user: 'two', userName: 'Other' })]) {
    const page = open(new WrappedPage())
    leave()
    finish({ Items: [movie('Private')], TotalRecordCount: 2 })
    await new Promise(setImmediate)
    assert.equal(page.selected, undefined)
    assert.doesNotMatch(words(page.el), /Private/)
  }
  assert.equal(calls, 2)
})

test('a sparse history shows only known facts, without placeholder rankings or artwork', async (t) => {
  const Items = [movie('unknown', undefined, { ImageTags: {}, RunTimeTicks: null })]
  begin(t, async () => ({ Items, TotalRecordCount: 1 }))
  const page = open(new WrappedPage())
  await until(() => page.selected)
  assert.equal(page.pictures.length, 0)
  assert.equal(page.lines.length, 1)
  assert.match(words(page.el), /1 movieBusiest monthApril/)
  assert.doesNotMatch(words(page.el), /0 episodes|runtime|Top shows|Top genre|Longest movies/)
  press('ok', 'down', 'left', 'up')
  assert.equal(top(), page)
  assert.equal(page.line, page.years)
})
