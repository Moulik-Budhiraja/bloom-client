import test from 'node:test'
import assert from 'node:assert/strict'
import { FakePlane, pictures, wait } from './setup.mjs'
const { app, changed, load, start, useAccount } = await import('../src/app.js')
const art = await import('../src/art.js')
const { HomePage, LibraryPage } = await import('../src/pages.js')
const { titleData, TitlePage } = await import('../src/title.js')
const { Row, Grid } = await import('../src/ui.js')
const player = await import('../src/player.js')
const { write } = await import('../src/store.js')

const account = { base: 'http://server', user: '12345678', token: 't', version: '12.1.0', userName: 'Someone' }
const movies = (n, seen = []) => Array.from({ length: n }, (x, i) => ({ Id: `m${i}`, Name: `Movie ${i}`, Type: 'Movie', ImageTags: { Primary: 'p' }, UserData: { Played: seen.includes(i) } }))
/** Answers by path, each after a while. */
function answer(routes, ms = 5) {
  const asked = []
  globalThis.fetch = async (url, { method } = {}) => {
    asked.push(`${method} ${url.replace(account.base, '').split('?')[0]}`)
    await wait(ms)
    const path = url.replace(account.base, ''), key = Object.keys(routes).find((x) => path.startsWith(x))
    return { ok: true, text: async () => JSON.stringify(key ? routes[key](path) : { Items: [], TotalRecordCount: 0 }) }
  }
  return asked
}

test('focus stays on a poster when the list is fetched again and something has changed', async () => {
  useAccount(account)
  let seen = []
  answer({ '/Items?': () => ({ Items: movies(30, seen), TotalRecordCount: 30 }) })
  const page = new LibraryPage({ Id: 'lib', Name: 'Movies', CollectionType: 'movies' })
  start(page)
  await wait(30)
  page.key('right'); page.key('right')
  assert.equal(page.line, page.grid)
  assert.equal(page.grid.at, 2)
  seen = [2]
  // Within 20 seconds the copy counts as new, so the server is asked only after something was marked.
  changed()
  await page.load()
  assert.equal(page.grid.items[2].UserData.Played, true)
  assert.equal(page.line, page.grid)
  assert.equal(page.grid.at, 2)
})

test('a few pictures load at a time, and those that left the screen aren\u2019t waited for', () => {
  while (pictures.length) pictures.shift().onload()
  let done = 0
  const cancel = Array.from({ length: 30 }, (x, i) => art.load(new Image(), `http://server/${i}`, () => { done++ }, () => {}))
  assert.equal(pictures.length, 10)
  // The first twenty scroll away before they're here.
  for (const stop of cancel.slice(0, 20)) stop()
  assert.deepEqual(pictures.filter((x) => x.src).map((x) => x.src), Array.from({ length: 10 }, (x, i) => `http://server/${i + 20}`))
  for (const picture of pictures.filter((x) => x.src)) picture.onload()
  assert.equal(done, 10)
  // One that was here before doesn't queue.
  const again = new Image()
  art.load(again, 'http://server/25', () => {}, () => {})
  assert.equal(again.src, 'http://server/25')
})

test('a page that opens while its data is on the way doesn\u2019t ask twice, and hears of the early part', async () => {
  let asked = 0
  const fetcher = async (early) => { asked++; await wait(5); early({ part: 1 }); await wait(15); return { all: 1 } }, heard = []
  const first = load('thing', fetcher, () => {})
  await wait(10)
  await Promise.all([first, load('thing', fetcher, (x) => heard.push(x))])
  assert.equal(asked, 1)
  assert.deepEqual(heard, [{ part: 1 }, { all: 1 }])
})

test('a show can be played before its episodes and what\u2019s like it are known', async () => {
  answer({ '/Items/show?': () => ({ Id: 'show', Type: 'Series', Name: 'Show' }), '/Shows/show/Seasons': () => ({ Items: [{ Id: 's1', IndexNumber: 1 }] }), '/Shows/NextUp': () => ({ Items: [{ Id: 'e3', SeasonId: 's1' }] }), '/Shows/show/Episodes': () => ({ Items: [{ Id: 'e3', Name: 'Three' }] }) })
  app.client.forget()
  const heard = []
  const data = await titleData({ Id: 'show', Type: 'Series' }, (x) => heard.push(x))
  assert.equal(heard[0].upNext.Id, 'e3')
  assert.equal(heard[0].episodes, null)
  assert.deepEqual(data.episodes.map((x) => x.Id), ['e3'])
})

test('home shows what it had last time without waiting, and asks for everything at once', async () => {
  const library = { Id: 'lib', Name: 'Movies', CollectionType: 'movies' }
  write(`page views ${account.user}`, [library])
  write(`page home ${account.user}`, { resume: [], next: [], shelves: [{ id: 'lib', name: 'Movies', items: movies(8) }] })
  useAccount(account)
  const asked = answer({ '/UserViews': () => ({ Items: [library] }), '/Items/Latest': () => movies(9) }, 20)
  const page = new HomePage()
  start(page)
  assert.equal(page.rows.lib.items.length, 8)
  assert.ok(asked.includes('GET /UserViews') && asked.includes('GET /Items/Latest'))
  await wait(60)
  assert.equal(page.rows.lib.items.length, 9)
  assert.equal(page.line, page.rows.lib)
  page.hidden()
})

test('a film that was opened ahead is let go once nothing moves, or before the next one', async () => {
  const plane = new FakePlane()
  globalThis.webapis = { avplay: plane }
  const film = (id) => ({ Id: id, Type: 'Movie', Name: id })
  answer({ '/Items/': (path) => (/PlaybackInfo/.test(path) ? { PlaySessionId: 'x', MediaSources: [{ Id: 'a', Container: 'mkv', SupportsDirectPlay: true, MediaStreams: [{ Type: 'Video', Codec: 'hevc', Width: 3840, VideoRangeType: 'HDR10' }] }] } : film('a')) })
  app.pressedAt = 0
  player.ready(film('a'), true)
  await wait(60)
  assert.equal(plane.state, 'READY')
  app.pressedAt = Date.now()
  player.drop()
  await wait(50)
  assert.equal(plane.state, 'READY')
  app.pressedAt = 0
  player.ready(film('b'), true)
  await wait(60)
  assert.equal(plane.calls.filter((x) => x === 'open').length, 2)
  // The one before must not take this one with it when its time comes.
  await wait(800)
  assert.equal(plane.state, 'READY')
  player.drop(true)
  assert.equal(plane.state, 'NONE')
  // A row that plays right away leaves HDR alone until then, because it can change the TV's whole picture.
  player.ready(film('c'), true, true)
  await wait(60)
  assert.equal(plane.state, 'NONE')
  player.drop(true)
  delete globalThis.webapis
})

const card = (x) => ({ picture: `http://server/${x.Id}.jpg`, title: x.Name, line: '', isPlayed: x.UserData.Played })
test('what shows the same after a refresh stays on the screen instead of blinking', () => {
  for (const line of [new Row({ items: movies(9), shape: 'poster', draw: card }), new Grid({ shape: 'poster', draw: card })]) {
    const set = (items) => line.set(items, items.length)
    set(movies(9))
    const before = [0, 1, 2, 3].map((i) => line.cards.get(i)), image = before[2].firstChild.firstChild
    // The third was watched, and a new one came in at the front.
    set([{ Id: 'new', Name: 'New', Type: 'Movie', UserData: {} }].concat(movies(9, [2])))
    assert.equal(line.cards.get(1), before[0])
    assert.equal(line.cards.get(2), before[1])
    assert.equal(line.cards.get(4), before[3])
    // Even that one keeps its picture.
    assert.notEqual(line.cards.get(3), before[2])
    assert.equal(line.cards.get(3).firstChild.firstChild, image)
    const drawn = Array.from(line.cards.values())
    assert.equal(new Set(drawn).size, drawn.length)
    assert.deepEqual(new Set(drawn[0].parentNode.children), new Set(drawn))
  }
})

test('the buttons on a title stay when the server says what was known, and act on what it said last', async () => {
  const film = (seen) => ({ Id: 'm1', Name: 'Movie', Type: 'Movie', ImageTags: { Primary: 'p' }, UserData: { Played: seen } })
  const asked = answer({ '/Items/m1?': () => film(false) })
  app.client.forget()
  changed()
  const page = new TitlePage(film(false)), buttons = page.actions.list.map((x) => x.el)
  start(page)
  await wait(40)
  assert.notEqual(page.item, undefined)
  assert.deepEqual(page.actions.list.map((x) => x.el), buttons)
  page.actions.list[1].run()
  assert.equal(page.item.UserData.Played, true)
  assert.notEqual(page.actions.list[1].el, buttons[1])
  await wait(20)
  page.actions.list[1].run()
  assert.equal(page.item.UserData.Played, false)
  assert.deepEqual(asked.filter((x) => /PlayedItems/.test(x)).map((x) => x.split(' ')[0]), ['POST', 'DELETE'])
})

test('going from one library to the next keeps home under it', async () => {
  const libraries = ['a', 'b'].map((x) => ({ Id: x, Name: x, CollectionType: 'movies' }))
  write(`page views ${account.user}`, libraries)
  useAccount(account)
  answer({ '/UserViews': () => ({ Items: libraries }), '/Items?': () => ({ Items: movies(3), TotalRecordCount: 3 }) })
  const home = new HomePage()
  start(home)
  home.bar.list[1].run()
  assert.equal(app.pages[1].name, 'a')
  app.pages[1].bar.list[2].run()
  assert.deepEqual(app.pages.map((x) => x.name), [undefined, 'b'])
  assert.equal(app.pages[0], home)
  app.pages[1].bar.list[0].run()
  assert.deepEqual(app.pages, [home])
  home.hidden()
  useAccount(null)
})
