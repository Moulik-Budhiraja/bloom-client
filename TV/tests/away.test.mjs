// What pages do while the server can't be reached, and once it's back.
import test from 'node:test'
import assert from 'node:assert/strict'
import { pictures, wait } from './setup.mjs'
const { app, changed, close, disconnect, open, retry, SHORT, start, startOver, useAccount } = await import('../src/app.js')
const { Client, ServerError } = await import('../src/api.js')
const { HomePage, LibraryPage, ListPage, SearchPage } = await import('../src/pages.js')
const { titleData, TitlePage } = await import('../src/title.js')
const { setLocal, setPref } = await import('../src/preferences.js')
const { Page } = await import('../src/ui.js')
const { read, write } = await import('../src/store.js')

const account = { base: 'http://server', user: '12345678', token: 't', version: '12.1.0', userName: 'Someone' }, library = { Id: 'lib', Name: 'Movies', CollectionType: 'movies' }
const movies = (n, from = 0) => Array.from({ length: n }, (x, i) => ({ Id: `m${from + i}`, Name: `${server.name} ${from + i}`, Type: 'Movie', ImageTags: server.hasPictures ? { Primary: 'p' } : {}, UserData: {} }))
const show = () => Object.assign({ Id: 'show', Name: 'Show', Type: 'Series' }, server.hasPictures && { ImageTags: { Logo: 'l' }, BackdropImageTags: ['b'] })
const number = (path, name) => +(path.match(new RegExp(`[?&]${name}=(\\d+)`)) || [0, 0])[1]
let people = 0
/** A server with a list of 450 films. It's away for as long as `status` says so: 0 is for one that can't be reached. Without that it's away only for what has one of the `lost` words in its address, and says so after `late` ms. What has one of the `refused` words it won't give, and what has one of the words in `says` gets that. Someone is in the middle of something only with `isWatching`, titles have pictures only with `hasPictures`, and the list has none with `isEmpty`. */
const server = { status: null, lost: [], refused: [], says: {}, late: 2, isWatching: false, hasPictures: false, isEmpty: false, name: 'Movie', asked: [], count: (part) => server.asked.filter((x) => x.includes(part)).length }
globalThis.fetch = async (url) => {
  const path = url.replace(account.base, ''), isLost = server.status == null && server.lost.some((x) => path.includes(x)), status = isLost ? 503 : server.status == null && server.refused.some((x) => path.includes(x)) ? 500 : server.status
  server.asked.push(path)
  await wait(isLost ? server.late : 2)
  if (status === 0) throw new TypeError('Failed to fetch')
  if (status) return { ok: false, status, text: async () => '' }
  if (path === '/Sessions') return { ok: true, status: 200, text: async () => JSON.stringify(server.says[path] || []) }
  const count = server.isEmpty ? 0 : 450, from = number(path, 'startIndex'), list = path.startsWith('/UserViews') ? [library] : server.isWatching && path.startsWith('/UserItems/Resume') ? movies(3, 500) : server.isWatching && path.startsWith('/Shows/NextUp') ? movies(3, 600) : path.startsWith('/Items?') ? movies(Math.max(0, Math.min(number(path, 'limit') || 100, count - from)), from) : []
  const said = Object.keys(server.says).find((x) => path.includes(x)), found = said ? { Items: server.says[said], TotalRecordCount: server.says[said].length } : path.startsWith('/Items/show?') ? Object.assign(show(), { People: [{ Id: 'someone', Name: 'Someone', Type: 'Actor' }] }) : path.startsWith('/Shows/show/Seasons') ? { Items: [{ Id: 's1', Name: 'Season 1', IndexNumber: 1 }, { Id: 's2', Name: 'Season 2', IndexNumber: 2 }] }
    : path.includes('/Similar') ? { Items: movies(3) } : path.includes('/Persons') ? { Items: [{ Id: 'someone', Name: 'Someone', Type: 'Person' }] } : path.includes('/Episodes') ? { Items: movies(3, path.includes('seasonId=s2') ? 20 : 0) } : path.startsWith('/Genres') ? { Items: [{ Id: 'drama', Name: 'Drama' }] } : path.startsWith('/LiveTv/Channels') ? { Items: [{ Id: 'one', Name: 'One', Type: 'TvChannel' }] } : { Items: list, TotalRecordCount: count }
  return { ok: true, status: 200, text: async () => JSON.stringify(found) }
}
function begin(status) {
  // Somebody new each time, because pages are kept for each user.
  account.user = `someone${++people}`
  useAccount(account)
  // Only the page requests count here. A test that needs another device starts polling itself.
  disconnect()
  server.status = status
  server.lost = []
  server.refused = []
  server.says = {}
  server.late = 2
  server.isWatching = false
  server.hasPictures = false
  server.isEmpty = false
  server.name = 'Movie'
  server.asked = []
}
/** Waits for as long as a busy machine may need. */
async function until(is, what) { for (let i = 0; i < 2000; i++) { if (is()) return; await wait(10) } assert.fail(`never: ${what}`) }
/** Whether it's the very same thing. Saying how two pages differ would take all the memory there is. */
const same = (a, b, what) => assert.ok(a === b, what || 'something else')
const said = (page) => page.note && page.note.children[0].words
/** The addresses of the pictures that something waits for. */
const wanted = () => pictures.filter((x) => x.src).map((x) => x.src)
/** All of them come, or none does. */
function end(how) { while (pictures.length) { const one = pictures.shift(); if (one.src && one[how]) one[how]() } }
const coming = () => wanted().filter((x) => /\/m\d+\//.test(x)), card = (line, i) => line.cards.get(i)
/** The covers of a line come to nothing, and so do those that waited for their turn. */
async function loseCovers(line) {
  await until(() => coming().length, 'covers')
  while (coming().length) { end('onerror'); await wait(20) }
  assert.ok(card(line, 0).firstChild.isLost)
}

test('home keeps what it had and is up to date once the server is back', async () => {
  begin(0)
  write(`page views ${account.user}`, [library])
  write(`page home ${account.user}`, { resume: [], next: [], shelves: [{ id: 'lib', name: 'Movies', items: movies(8) }] })
  useAccount(account)
  disconnect()
  const page = new HomePage()
  start(page)
  await until(() => server.count('/UserViews') > 2, 'home asks again')
  assert.equal(page.rows.lib.items.length, 8)
  same(page.line, page.rows.lib)
  page.key('right')
  server.status = null
  await until(() => page.rows.lib.items.length === 30, 'home is up to date')
  assert.equal(page.rows.lib.at, 1)
  assert.equal(page.misses, 0)
  const asked = server.count('/UserViews')
  await wait(1200)
  assert.equal(server.count('/UserViews'), asked, 'nothing more is asked for')
  page.hidden()
})

test('the message at the start stays as it is until home can open', async () => {
  begin(503)
  start(new HomePage())
  await until(() => !(app.pages[0] instanceof HomePage), 'a message')
  const [page] = app.pages
  page.key('right')
  await until(() => server.count('/UserViews') > 1, 'it asks again')
  same(app.pages[0], page)
  assert.equal(page.line.at, 1)
  assert.equal(server.count('/UserItems/Resume'), 0)
  server.status = null
  await until(() => app.pages[0] instanceof HomePage && app.pages[0].rows.lib, 'home')
  app.pages[0].hidden()
})

test('pages opened while the server is away fill once it\u2019s back', async () => {
  begin(0)
  const live = new LibraryPage({ Id: 'live', Name: 'Live TV', CollectionType: 'livetv' }), search = new SearchPage(), pages = [
    [new ListPage('Someone', { personIds: 'p' }), (page) => page.grid],
    [new LibraryPage(library), (page) => page.grid],
    [live, (page) => page.grid],
    [new TitlePage({ Id: 'show', Name: 'Show', Type: 'Series' }), (page) => page.data && page.data.seasons.length],
    [search, (page) => page.rows.Movies, (page) => page.find('movie')],
  ]
  search.input.el.focus = () => {}
  start(new Page())
  for (const [page, isFull, then] of pages) {
    server.status = 0
    open(page)
    if (then) then(page)
    await until(() => page.misses, 'a miss')
    assert.ok(!isFull(page))
    if (page.say) assert.equal(said(page), 'Can’t reach the server.')
    server.status = null
    await until(() => isFull(page), `the page that says ${page.name || page.el.className}`)
    await until(() => !page.misses, 'all of it')
    assert.ok(!page.note)
    close()
  }
})

test('an answer that says no isn\u2019t asked for again', async () => {
  for (const status of [401, 403, 404, 500]) {
    begin(status)
    start(new Page())
    const page = open(new ListPage('Someone', { personIds: 'p' }))
    await until(() => said(page), 'a message')
    assert.equal(page.misses, 0)
    assert.equal(server.count('/Items?'), 1)
  }
})

test('nothing is asked for behind another page or a film', async () => {
  begin(0)
  const under = new Page(), page = new ListPage('Someone', { personIds: 'p' })
  start(under)
  open(page)
  await until(() => page.misses, 'a miss')
  app.player = {}
  const asked = server.asked.length
  await wait(1300)
  assert.equal(server.asked.length, asked)
  app.player = null
  // It loads when the film is over, and goes on from there.
  page.shown(false)
  await until(() => page.misses > 1, 'another miss')
  close()
  const before = server.asked.length
  await wait(2300)
  assert.equal(server.asked.length, before)
})

test('a gap in a long list is filled, and only one page finds out when', async () => {
  begin(null)
  start(new Page())
  const page = open(new ListPage('Someone', { personIds: 'p' }))
  await until(() => page.grid, 'a list')
  page.stopGetting()
  server.status = 0
  server.asked = []
  for (const i of [120, 250, 400]) page.grid.need(i)
  await until(() => server.count('startIndex=100') > 1, 'the first one is asked for again')
  assert.equal(server.count('startIndex=200'), 1)
  assert.equal(server.count('startIndex=400'), 1)
  server.status = null
  await until(() => [120, 250, 400].every((i) => page.grid.items[i]), 'all of them')
  assert.equal(server.count('startIndex=0'), 0)
  close()
})

test('a part that the server refuses doesn\u2019t hold up the ones that were lost', async () => {
  begin(null)
  start(new Page())
  const page = open(new ListPage('Someone', { personIds: 'p' })), isOver = (part) => () => page.grid.asked[part] === null
  await until(() => page.grid, 'a list')
  page.stopGetting()
  server.refused = ['startIndex=100']
  server.lost = ['startIndex=400']
  page.grid.need(120)
  await until(isOver(1), 'a no')
  page.grid.need(420)
  await until(() => server.count('startIndex=400') > 1, 'the lost one is asked for again')
  server.lost = []
  await until(() => page.grid.items[420], 'the lost one')
  assert.equal(server.count('startIndex=100'), 1)
  // The one that finds out for the others is refused in the end.
  server.lost = ['startIndex=100', 'startIndex=200']
  server.refused = []
  page.grid.need(120)
  await until(isOver(1), 'one that\u2019s lost')
  page.grid.need(220)
  await until(isOver(2), 'another')
  server.lost = []
  server.refused = ['startIndex=100']
  await until(() => page.grid.items[220], 'the other one')
  assert.equal(page.grid.items[120], undefined)
  close()
})

test('a list in a random order isn\u2019t mixed again under someone\u2019s eyes', async () => {
  begin(null)
  start(new Page())
  const page = open(new ListPage('Someone', { personIds: 'p', sortBy: 'Random' }))
  await until(() => page.grid, 'a list')
  server.status = 0
  changed()
  await page.load()
  assert.ok(!page.misses)
  close()
})

test('an answer may take long, but not stop on the way', async (t) => {
  // Only the clock of the test goes on, or a busy machine could take longer over the parts than the whole may.
  t.mock.timers.enable({ apis: ['setTimeout'] })
  const after = (ms) => new Promise((resolve) => setTimeout(resolve, ms)), pass = async (ms) => { for (let i = 0; i < ms; i += 10) { t.mock.timers.tick(10); await new Promise((resolve) => setImmediate(resolve)) } }
  const client = new Client(account), before = globalThis.fetch, bytes = new TextEncoder().encode('{"a":"déjà vu"}')
  let isGone = false
  const from = (read) => { globalThis.fetch = async () => ({ ok: true, body: { getReader: () => ({ read, cancel: async () => { isGone = true } }) } }) }
  // A letter that's in two pieces, and more time for all of them than one may take.
  let at = 0
  from(async () => { await after(300); return at < bytes.length ? { done: false, value: bytes.slice(at, at += 2) } : { done: true } })
  const slow = client.get('/slow', null, 400)
  await pass(5000)
  assert.deepEqual(await slow, { a: 'déjà vu' })
  assert.equal(isGone, false)
  at = 0
  from(() => (at ? new Promise(() => {}) : Promise.resolve({ done: false, value: bytes.slice(at, at += 6) })))
  const stuck = assert.rejects(client.get('/stuck', null, 400), (e) => e.isAway)
  await pass(1000)
  await stuck
  assert.equal(isGone, true)
  from(async () => { throw new TypeError('network error') })
  await assert.rejects(client.get('/cut', null, 50), (e) => e.isAway)
  globalThis.fetch = before
})

test('a row that home lacks comes by itself, and the others don\u2019t wait for it', async () => {
  for (const late of [2, 1200]) for (const [part, row] of [['/UserItems/Resume', 'resume'], ['/Shows/NextUp', 'next'], ['DateCreated', 'lib']]) {
    begin(null)
    server.isWatching = true
    server.lost = [part]
    server.late = late
    const page = new HomePage(), others = ['resume', 'next', 'lib'].filter((x) => x !== row)
    start(page)
    await until(() => others.every((x) => page.rows[x]), 'the others')
    assert.ok(!page.rows[row])
    if (late > 1000) assert.ok(!page.misses, 'they were there first')
    await until(() => page.misses, 'a miss')
    server.lost = []
    await until(() => page.rows[row] && !page.misses, row)
    // Only what was missing is asked for twice. Next up goes without what's in Continue watching, so it depends on that.
    const parts = { resume: '/UserItems/Resume', next: '/Shows/NextUp', lib: 'DateCreated' }
    assert.deepEqual(Object.keys(parts).filter((x) => server.count(parts[x]) > 1), row === 'resume' ? ['resume', 'next'] : [row])
    same(app.pages[0], page)
    assert.deepEqual(page.lines.filter((x) => Object.values(page.rows).includes(x)), ['resume', 'next', 'lib'].map((x) => page.rows[x]))
    page.hidden()
  }
})

test('home gives up on a row that never comes', async () => {
  begin(null)
  server.isWatching = true
  server.lost = ['DateCreated']
  const page = new HomePage()
  start(page)
  await until(() => page.misses > 1, 'another miss')
  await wait(2300)
  assert.equal(server.count('DateCreated'), 2, 'the server is there')
  assert.equal(server.count('/Shows/NextUp'), 1)
  // Someone who comes back to the page gets all of it anew.
  await page.load()
  assert.equal(server.count('DateCreated'), 3)
  assert.equal(server.count('/Shows/NextUp'), 2)
  page.hidden()
})

test('home goes on asking for a row when the server goes away meanwhile', async () => {
  begin(null)
  server.isWatching = true
  server.lost = ['DateCreated']
  const page = new HomePage()
  start(page)
  await until(() => page.misses, 'a miss')
  server.status = 0
  await until(() => server.count('DateCreated') > 2, 'the row is asked for')
  assert.equal(server.count('/Shows/NextUp'), 1, 'the others are there')
  await until(() => !page.isLoading, 'an answer')
  // While it does that, something wants the whole page.
  await Promise.all([page.load(false, true), page.load()])
  assert.equal(server.count('/Shows/NextUp'), 2)
  server.status = null
  server.lost = []
  await until(() => page.rows.lib && !page.misses, 'all of home')
  assert.deepEqual(['resume', 'next', 'lib'].map((x) => page.rows[x].items.length), [3, 3, 30])
  page.hidden()
})

test('a page that\u2019s loaded again keeps what doesn\u2019t come this time', async () => {
  begin(null)
  const home = new HomePage()
  start(home)
  await until(() => home.rows.lib && !home.isLoading, 'home')
  server.lost = ['DateCreated']
  await home.load()
  assert.equal(home.rows.lib.items.length, 30)
  assert.equal(home.misses, 1)
  server.lost = []
  await until(() => !home.misses, 'all of home')
  home.hidden()

  const title = open(new TitlePage({ Id: 'show', Name: 'Show', Type: 'Series' }))
  await until(() => title.data && title.data.similar.length, 'the show')
  title.showRest()
  const { data } = title
  assert.equal(data.upNext.Id, 'm0')
  server.lost = ['/Similar', '/Seasons', 'IsResumable', '/NextUp', '/Episodes']
  changed()
  title.load()
  await until(() => title.misses, 'a miss')
  for (const part of ['similar', 'seasons', 'episodes', 'upNext']) assert.deepEqual(title.data[part], data[part], part)
  // With the rest there both times, it's given up.
  await until(() => title.misses > 1, 'another miss')
  const asked = server.count('/Similar')
  await wait(2300)
  assert.equal(server.count('/Similar'), asked)
  close()
})

test('what a title lacked the first time comes in where it belongs', async () => {
  begin(null)
  start(new Page())
  server.lost = ['/Seasons', '/Similar']
  const title = open(new TitlePage({ Id: 'show', Name: 'Show', Type: 'Series' }))
  await until(() => title.data && title.data.episodes, 'the show')
  title.showRest()
  assert.ok(title.cast && !title.seasons)
  // Each line is where the ones above it leave it.
  Object.defineProperty(title.cast.el, 'offsetTop', { get: () => 1300 + 571 * title.scroll.children.indexOf(title.cast.el) })
  title.focus(title.cast)
  const { y } = title
  assert.equal(y, title.cast.el.offsetTop - 96)
  server.lost = []
  await until(() => title.seasons && title.similar, 'the rest')
  assert.deepEqual(title.lines.slice(-4).map((x) => [title.seasons, title.row, title.cast, title.similar].indexOf(x)), [0, 1, 2, 3])
  // Someone who's further down still sees what they were looking at.
  same(title.line, title.cast)
  assert.equal(title.y, y + 2 * 571)
  close()
})

test('a search that\u2019s made again keeps what it found', async () => {
  begin(null)
  const page = new SearchPage()
  page.input.el.focus = () => {}
  start(new Page())
  open(page)
  server.lost = ['/Persons']
  await page.find('movie')
  assert.ok(page.rows.Movies && !page.rows.People)
  server.lost = ['includeItemTypes=Movie&']
  await until(() => page.rows.People, 'the people')
  assert.ok(page.rows.Movies, 'the films stay')
  server.status = 0
  await page.find('movie')
  assert.ok(page.rows.Movies && page.rows.People && !page.note)
  // Other words are another search, with waits of its own.
  assert.ok(page.misses > 1)
  await page.find('movies')
  assert.equal(page.misses, 1)
  assert.ok(!page.rows.Movies && page.note)
  close()
})

test('a list that was opened from its copy is up to date once the server is back', async () => {
  begin(0)
  write(`page list library lib ${account.user}`, { Items: movies(100).map((x) => Object.assign(x, { Name: 'Old' })), TotalRecordCount: 450 })
  start(new Page())
  const page = open(new LibraryPage(library))
  await until(() => page.grid, 'the copy')
  // The rest of the list is asked for as well.
  await until(() => page.grid.misses, 'a gap')
  assert.equal(page.grid.items[0].Name, 'Old')
  server.status = null
  await until(() => page.grid.items[0].Name === 'Movie 0' && page.grid.items[449], 'all that\u2019s new')
  assert.ok(!page.misses && !page.grid.misses)
  close()
})

test('a message that\u2019s there already isn\u2019t drawn again', async () => {
  begin(0)
  start(new Page())
  const page = open(new ListPage('Someone', { personIds: 'p' }))
  await until(() => page.note, 'a message')
  const { note } = page
  await until(() => page.misses > 1, 'another miss')
  same(page.note, note)
  close()
})

test('nothing is asked for while the TV is off', async () => {
  begin(0)
  start(new Page())
  const page = open(new ListPage('Someone', { personIds: 'p' }))
  await until(() => page.misses, 'a miss')
  document.hidden = true
  const asked = server.asked.length
  await wait(1300)
  assert.equal(server.asked.length, asked)
  document.hidden = false
  server.status = null
  page.shown(false)
  await until(() => page.grid, 'the list')
  close()
})

test('a request that hangs is called off', async () => {
  const client = new Client(account), before = globalThis.fetch
  let signal
  globalThis.fetch = (url, options) => { signal = options.signal; return new Promise(() => {}) }
  await assert.rejects(client.get('/hangs', null, 30), (e) => e.isAway)
  assert.ok(signal.aborted)
  globalThis.fetch = before
})

test('a server that\u2019s only slow isn\u2019t asked without end', async () => {
  const late = () => Object.assign(new ServerError(0), { since: Date.now() - 20000 })
  for (const [status, most] of [[null, 2], [0, 3]]) {
    begin(status)
    const page = new Page()
    let tries = 0
    const work = () => { tries++; return retry(page, late(), work) }
    start(page)
    await work()
    // One more after a second, and after two more only if it's away.
    await until(() => tries >= most, 'another try')
    await wait(2300)
    if (most === 2) assert.equal(tries, 2)
    retry(page)
  }
})

test('a list sorted another way starts from its top, however late it comes', async () => {
  for (const goesOn of [true, false]) {
    begin(null)
    start(new Page())
    const page = open(new LibraryPage(library))
    await until(() => page.grid, 'a list')
    page.focus(page.choices)
    page.wasUsed = true
    server.status = 0
    server.name = 'Newest'
    page.pick({ sort: 1 })
    await until(() => page.misses, 'a miss')
    // Someone goes on down the list that's still there.
    if (goesOn) {
      for (let i = 0; i < 8; i++) page.key('down')
      assert.ok(page.grid.at > 20 && page.y > 0)
    }
    server.status = null
    await until(() => page.grid.items[0].Name === 'Newest 0', 'the other list')
    same(page.line, goesOn ? page.grid : page.choices)
    assert.equal(!!page.grid.hasFocus, goesOn)
    assert.equal(page.grid.at, 0)
    assert.ok(page.grid.cards.has(0))
    assert.equal(page.y, 0)
    close()
  }
})

test('a sort that\u2019s picked once more leaves the list as it is', async () => {
  for (const isAway of [false, true]) {
    begin(null)
    start(new Page())
    const page = open(new LibraryPage(library))
    await until(() => page.grid, 'a list')
    const { grid } = page
    page.focus(page.choices)
    page.wasUsed = true
    if (isAway) {
      // Another one was picked first, which can't be had.
      server.status = 0
      page.pick({ sort: 1 })
      await until(() => page.misses, 'a miss')
      changed()
    }
    page.pick({ sort: 0 })
    for (let i = 0; i < 8; i++) page.key('down')
    const { at } = grid, { y } = page
    assert.ok(at > 20 && y > 0)
    if (isAway) await until(() => page.misses, 'a miss')
    // Something has changed by the time the page is back from a film.
    server.status = null
    server.name = 'Seen'
    changed()
    page.shown(false)
    await until(() => page.grid.items[0].Name === 'Seen 0', 'what\u2019s new')
    same(page.grid, grid)
    same(page.line, grid)
    assert.deepEqual([grid.at, page.y], [at, y])
    close()
  }
})

test('a random order that\u2019s picked once more starts from its top', async () => {
  begin(null)
  const all = movies(100)
  server.says = { 'sortBy=Random': all }
  start(new Page())
  const page = open(new LibraryPage(library))
  await until(() => page.grid, 'a list')
  page.pick({ sort: 5 })
  await until(() => page.grid.count === 100, 'a random order')
  server.says = { 'sortBy=Random': all.slice().reverse() }
  changed()
  page.pick({ sort: 5 })
  await until(() => page.grid.items[0].Id === 'm99', 'another one')
  assert.equal(page.grid.at, 0)
  // Within a moment it's the same one, and then what's new comes into that.
  page.pick({ sort: 5 })
  await wait(100)
  const { grid } = page
  page.focus(grid)
  for (let i = 0; i < 4; i++) page.key('down')
  const { Id } = grid.items[grid.at]
  server.says = { 'sortBy=Random': all }
  changed()
  await page.load()
  same(page.grid, grid)
  assert.equal(grid.items[0].Id, 'm0')
  assert.equal(grid.items[grid.at].Id, Id)
  close()
})

test('an empty list doesn\u2019t say that the server is away once it\u2019s back', async () => {
  begin(null)
  server.isEmpty = true
  start(new Page())
  const page = open(new LibraryPage(library))
  await until(() => page.note, 'a word')
  assert.equal(said(page), 'Nothing here')
  // The TV wakes up later, before its network is there.
  server.status = 0
  changed()
  page.shown(false)
  await until(() => page.misses, 'a miss')
  server.status = null
  await until(() => !page.misses, 'an answer')
  assert.equal(said(page), 'Nothing here')
  // What was never there can only say so.
  server.status = 0
  page.pick({ keep: 1 })
  await until(() => page.misses, 'a miss')
  assert.equal(said(page), 'Can’t reach the server.')
  // The one from before is known, and it's too old by now to do without the server.
  changed()
  page.pick({ keep: 0 })
  await until(() => page.misses, 'a miss')
  assert.equal(said(page), 'Nothing here')
  close()
})

test('a title\u2019s page goes on asking when the server goes away after its first answer', async () => {
  begin(null)
  start(new Page())
  server.lost = ['/Similar', '/SpecialFeatures', '/Seasons', '/NextUp', 'includeItemTypes=Episode']
  const title = open(new TitlePage(show()))
  await until(() => title.misses, 'a miss')
  server.status = 0
  await until(() => title.misses > 1, 'another miss')
  server.status = null
  server.lost = []
  await until(() => !title.misses, 'all of it')
  assert.equal(title.data.seasons.length, 2)
  close()
})

test('covers that didn\u2019t come are asked for once more when the server is back', async () => {
  begin(null)
  server.hasPictures = true
  pictures.length = 0
  start(new Page())
  const page = open(new ListPage('Someone', { personIds: 'p' })), cover = (i) => page.grid.cards.get(i), covers = () => wanted().filter((x) => /\/m\d\//.test(x))
  await until(() => page.grid && page.grid.cards.size === 24 && covers().length, 'the covers')
  page.stopGetting()
  pictures.find((x) => x.src.includes('/m1/')).onload()
  server.status = 0
  end('onerror')
  const [lost, here] = [cover(0), cover(1)]
  assert.equal(lost.firstChild.children[0].tagName, 'B')
  changed()
  page.load()
  await until(() => page.misses, 'a miss')
  assert.deepEqual(covers(), [])
  server.status = null
  await until(() => !page.misses, 'an answer')
  assert.ok(covers().some((x) => x.includes('/m0/')))
  assert.ok(!covers().some((x) => x.includes('/m1/')))
  same(cover(1), here)
  end('onload')
  assert.deepEqual(cover(0).firstChild.children.map((x) => x.tagName), ['IMG'])
  // One that the server can't make isn't asked for each time the list is.
  cover(2).firstChild.isLost = true
  changed()
  await page.load()
  assert.deepEqual(covers(), [])
  close()
})

test('picking something else while the server is away leaves the covers alone', async () => {
  begin(null)
  server.hasPictures = true
  pictures.length = 0
  start(new Page())
  const page = open(new LibraryPage(library))
  await until(() => page.grid && page.grid.cards.size === 24, 'a list')
  page.showChoices('genre')
  await until(() => page.choices.list.length > 1, 'genres')
  page.stopGetting()
  await loseCovers(page.grid)
  const first = card(page.grid, 0)
  server.status = 0
  // Two sorts that can't be had, the one that's there and is new enough to do without the server, and the genres, which are too.
  for (const go of [() => page.pick({ sort: 1 }), () => page.pick({ sort: 2 }), () => page.pick({ sort: 0 }), () => page.showChoices('genre')]) {
    go()
    await wait(100)
    same(card(page.grid, 0), first)
  }
  server.status = null
  changed()
  await page.load()
  assert.ok(coming().some((x) => x.includes('/m0/')), 'the server is back')
  close()
})

test('pressing another season while the server is away leaves the pictures alone', async () => {
  begin(null)
  server.hasPictures = true
  pictures.length = 0
  start(new Page())
  const title = open(new TitlePage(show()))
  await until(() => title.data && title.data.episodes, 'the show')
  title.showRest()
  title.row.wake()
  await loseCovers(title.row)
  const first = card(title.row, 0)
  server.status = 0
  changed()
  title.seasons.list[1].run()
  await until(() => title.row.misses, 'a miss')
  title.seasons.list[0].run()
  await wait(200)
  same(card(title.row, 0), first)
  server.status = null
  await until(() => !title.row.misses && coming().some((x) => x.includes('/m0/')), 'the pictures')
  close()
})

test('typing something else while the server is away leaves the covers alone', async () => {
  begin(null)
  server.hasPictures = true
  pictures.length = 0
  start(new Page())
  const page = new SearchPage()
  page.input.el.focus = () => {}
  open(page)
  await page.find('movie')
  page.rows.Movies.wake()
  await loseCovers(page.rows.Movies)
  const first = card(page.rows.Movies, 0)
  server.status = 0
  await page.find('movie')
  assert.ok(page.misses)
  // What was found stays until it's known that there's nothing about the other words.
  const other = page.find('movies')
  same(card(page.rows.Movies, 0), first)
  await other
  close()
})

test('a title\u2019s art and logo come once the server is back', async () => {
  begin(0)
  server.hasPictures = true
  pictures.length = 0
  start(new Page())
  const title = open(new TitlePage(show())), all = [/Backdrop.*maxWidth=300&/, /Backdrop.*maxWidth=1920&/, /Logo/]
  await until(() => title.misses && all.every((x) => wanted().some((y) => x.test(y))), 'a miss')
  end('onerror')
  const name = title.name.children[0]
  assert.equal(name.tagName, 'H1')
  server.status = null
  await until(() => !title.misses, 'the show')
  await until(() => all.every((x) => wanted().some((y) => x.test(y))), 'its pictures')
  // The name is there until the logo is.
  same(title.name.children[0], name)
  end('onload')
  await until(() => title.behind.el.children.includes(title.behind.sharp), 'the art')
  assert.ok(title.behind.blur)
  assert.equal(title.name.children[0].tagName, 'IMG')
  close()
})

test('episodes that come late begin at the one that\u2019s wanted', async () => {
  for (const goesOn of [false, true]) {
    begin(null)
    start(new Page())
    server.lost = ['/Episodes']
    const title = open(new TitlePage(show(), { season: 's1', episode: 'm2' }))
    await until(() => title.misses, 'a miss')
    if (goesOn) title.key('right')
    server.lost = []
    await until(() => title.row.items.length, 'the episodes')
    assert.equal(title.row.at, 2)
    // Whoever pressed a button meanwhile stays where they are.
    same(title.line, goesOn ? title.actions : title.row)
    close()
  }
})

test('a show keeps its episode when the first episode cannot be fetched and clears it when there are none', async () => {
  for (const isGuess of [false, true]) {
    begin(null)
    const first = 'sortBy=ParentIndexNumber'
    server.says = { IsResumable: [], '/NextUp': [], [first]: [] }
    const old = { upNext: { Id: 'old', Type: 'Episode', SeasonId: 's2', ParentIndexNumber: 2 }, isGuess }
    server.lost = [first]
    const held = await titleData(show(), undefined, old)
    assert.equal(held.isShort, true)
    assert.deepEqual(held.upNext, old.upNext)
    assert.equal(held.isGuess, isGuess)
    server.lost = []
    const fresh = await titleData(show(), undefined, held)
    assert.equal(server.count(first), 2)
    assert.ok(!fresh.isShort)
    assert.equal(fresh.upNext, null)
    assert.equal(fresh.isGuess, false)
  }
})

test('a show goes to the season of its next episode once that\u2019s known', async () => {
  const episode = (Id, SeasonId, ParentIndexNumber) => ({ Id, Name: Id, Type: 'Episode', SeasonId, ParentIndexNumber, IndexNumber: 1 })
  // Without the next one it goes by the first there is, and without that one either it knows nothing.
  for (const [lost, goes] of [[['/NextUp']], [['IsResumable']], [['/NextUp', 'includeItemTypes=Episode']], [['/NextUp'], 'there'], [['/NextUp'], 'and back']]) {
    begin(null)
    start(new Page())
    server.says = { IsResumable: lost[0] === 'IsResumable' ? [episode('half', 's2', 2)] : [], '/NextUp': lost[0] === 'IsResumable' ? [] : [episode('next', 's2', 2)], 'sortBy=ParentIndexNumber': [episode('first', 's1', 1)] }
    server.lost = lost
    const title = open(new TitlePage(show())), next = () => title.data.upNext && title.data.upNext.Id
    await until(() => title.misses && title.row, 'a miss')
    assert.equal(title.season, 's1')
    assert.equal(next() || 'none', lost.length > 1 ? 'none' : 'first')
    // The second time there's a copy with the guess in it.
    await until(() => title.misses > 1, 'another miss')
    assert.equal(title.season, 's1')
    // Someone who's looking at the season keeps it, and so does whoever picked it themselves.
    if (goes) title.focus(goes === 'there' ? title.row : title.seasons)
    if (goes === 'and back') { title.key('right'); title.key('left'); title.focus(title.actions) }
    server.lost = []
    changed()
    title.load()
    await until(() => !title.misses, 'an answer')
    assert.equal(next(), lost[0] === 'IsResumable' ? 'half' : 'next')
    await until(() => title.season === (goes ? 's1' : 's2'), 'the season')
    await until(() => title.row.items[0].Id === (goes ? 'm0' : 'm20'), 'its episodes')
    close()
  }
})

test('a random order that\u2019s picked while the server is away comes once it\u2019s back', async () => {
  begin(null)
  start(new Page())
  const page = open(new LibraryPage(library))
  await until(() => page.grid, 'a list')
  server.status = 0
  server.name = 'Any'
  page.pick({ sort: 5 })
  await until(() => page.misses, 'a miss')
  server.status = null
  await until(() => page.grid.items[0].Name === 'Any 0', 'the other list')
  close()
})

test('going on down a list doesn\u2019t make the wait for a gap longer', async () => {
  begin(null)
  start(new Page())
  const page = open(new ListPage('Someone', { personIds: 'p' }))
  await until(() => page.grid, 'a list')
  const { grid } = page
  page.stopGetting()
  server.status = 0
  for (let i = 0; i < 4; i++) {
    grid.need(120 + i)
    await until(() => grid.asked[1] === null, 'a miss')
    // The first try after a second can come in between when the machine is busy.
    if (server.count('startIndex=100') === i + 1) assert.equal(grid.misses, 1)
  }
  server.status = null
  await until(() => grid.items[120] && !grid.misses, 'the gap')
  close()
})

test('suggestions, genres and a season\u2019s episodes come by themselves', async () => {
  begin(0)
  start(new Page())
  const search = new SearchPage()
  search.input.el.focus = () => {}
  open(search)
  await until(() => search.hints.misses, 'a miss')
  server.status = null
  await until(() => search.rows.Suggested, 'suggestions')
  close()

  const page = open(new LibraryPage(library)), names = () => page.choices.list.map((x) => x.el.children[0].words)
  await until(() => page.grid, 'a list')
  server.lost = ['/Genres']
  page.showChoices('genre')
  await until(() => page.choices.misses, 'a miss')
  assert.deepEqual(names(), ['Any genre'])
  server.lost = []
  await until(() => page.choices.list.length > 1, 'genres')
  assert.deepEqual(names(), ['Any genre', 'Drama'])
  // And they're there at once the next time.
  page.showChoices()
  page.showChoices('genre')
  assert.deepEqual(names(), ['Any genre', 'Drama'])
  close()

  const title = open(new TitlePage(show()))
  await until(() => title.data && title.data.episodes, 'the show')
  title.showRest()
  server.lost = ['/Episodes']
  title.seasons.list[1].run()
  await until(() => title.row.misses, 'a miss')
  assert.ok(!title.misses, 'the rest of the page is there')
  server.lost = []
  await until(() => title.row.items[0].Id === 'm20', 'the other season')
  close()
})

test('the message at the start looks again when the TV wakes up', async () => {
  begin(503)
  start(new HomePage())
  await until(() => !(app.pages[0] instanceof HomePage) && app.pages[0].misses, 'a message')
  const [page] = app.pages, asked = server.asked.length
  document.hidden = true
  await wait(1300)
  assert.equal(server.asked.length, asked)
  document.hidden = false
  server.status = null
  page.shown(false)
  await until(() => app.pages[0] instanceof HomePage, 'home')
  app.pages[0].hidden()
})

test('home asks for all of its rows again when they\u2019re old by the time it does', async () => {
  begin(null)
  server.isWatching = true
  server.lost = ['DateCreated']
  const page = new HomePage()
  start(page)
  await until(() => page.misses, 'a miss')
  page.since -= 300001
  await until(() => server.count('/Shows/NextUp') > 1, 'the others')
  page.hidden()
})

test('home retries the missing row with this TV’s choices and keeps the other device in the bar', async () => {
  for (const lost of ['/LiveTv/Recordings', '/Shows/NextUp']) {
    begin(null)
    start(new Page())
    setPref('hiddenLibraries.lib', true)
    setPref('homeSections', ['recordings', 'continueWatching', 'latest'])
    setPref('nextUpRewatching', true)
    setPref('nextUpDays', 30)
    server.isWatching = true
    server.lost = [lost]
    server.says = {
      '/UserViews': [library, { Id: 'tv', Name: 'Live', CollectionType: 'livetv' }],
      '/LiveTv/Recordings': [{ Id: 'r', Name: 'News', Type: 'Recording' }],
      '/Sessions': [{ Id: 'phone', UserId: account.user, DeviceId: 'other', DeviceName: 'Phone', NowPlayingItem: movies(1)[0] }],
    }
    const home = new HomePage()
    start(home)
    await until(() => home.misses, 'a missing row')
    await app.devices.follow()
    const { bar } = home
    assert.ok(bar.list.includes(bar.elsewhere))
    home.focus(bar)
    for (let i = 0; i < bar.list.indexOf(bar.elsewhere); i++) home.key('right')
    same(bar.list[bar.at], bar.elsewhere, 'focus before the retry')
    server.lost = []
    await until(() => !home.misses && home.rows.recordings && home.rows.next, 'the missing row')
    same(home.line, bar)
    same(bar.list[bar.at], bar.elsewhere)
    assert.equal(bar.elsewhere.words, 'Playing on Phone')
    assert.deepEqual(home.lines.slice(1).map((x) => x.items[0].Id), ['r', 'm500', 'm600'])
    for (const path of ['/LiveTv/Recordings', '/Shows/NextUp', '/UserItems/Resume']) assert.equal(server.count(path), path === lost ? 2 : 1)
    for (const path of server.asked.filter((x) => x.includes('/Shows/NextUp'))) {
      const query = new URL(path, account.base).searchParams
      assert.equal(query.get('enableRewatching'), 'true')
      assert.ok(Math.abs(Date.now() - new Date(query.get('nextUpDateCutoff')).getTime() - 30 * 86400000) < 60000)
    }
    assert.equal(server.count('/LiveTv/Channels') + server.count('parentId=lib'), 0)
    disconnect()
    start(new Page())
    assert.equal(app.devices.listeners.size, 0)
  }
})

test('a season that comes back uses this TV’s missing episode and logo settings', async () => {
  begin(null)
  start(new Page())
  setLocal('DisplayMissingEpisodes', true)
  setPref('DisplayMissingEpisodes', true)
  server.hasPictures = true
  server.says = { 'parentId=s2': [{ Id: 'gone', Name: 'Gone', Type: 'Episode', LocationType: 'Virtual' }] }
  pictures.length = 0
  const title = open(new TitlePage(show()))
  await until(() => title.row && wanted().some((x) => x.includes('/Logo')), 'the first season and a logo request')
  server.lost = ['parentId=s2']
  title.seasons.list[1].run()
  await until(() => title.row.misses, 'the second season fails')
  setPref('showsLogos', false)
  end('onerror')
  server.lost = []
  await until(() => !title.row.misses && title.row.items.some((x) => x.Id === 'gone'), 'the missing episode')
  assert.equal(server.count('parentId=s2'), 2)
  assert.equal(title.name.firstChild.tagName, 'H1')
  assert.equal(title.isLogoLost, false)
  assert.ok(!wanted().some((x) => x.includes('/Logo')))
  title.focus(title.row)
  title.row.at = title.row.items.findIndex((x) => x.Id === 'gone')
  title.key('ok')
  title.key('hold')
  assert.equal(app.player, null)
  assert.equal(server.count('/PlayedItems/') + server.count('/UserPlayedItems/'), 0)
  close()
})

function withTV() {
  begin(null)
  start(new Page())
  setLocal('homeSections', true)
  setLocal('nextUpDays', true)
  setPref('homeSections', ['recordings', 'continueWatching'])
  setPref('nextUpDays', 365)
  server.isWatching = true
  server.lost = ['/LiveTv/Recordings']
  server.says = {
    '/UserViews': [library, { Id: 'tv', Name: 'Live', CollectionType: 'livetv' }],
    '/LiveTv/Recordings': [{ Id: 'r', Name: 'News', Type: 'Recording' }],
    '/Sessions': [{ Id: 'phone', UserId: account.user, DeviceId: 'other', DeviceName: 'Phone', NowPlayingItem: movies(1)[0] }]
  }
  const page = new HomePage()
  start(page)
  return page
}
function finish() { disconnect(); start(new Page()); assert.equal(app.devices.listeners.size, 0) }
test('the remote control stays selected if the library changes while Home recovers', async () => {
  const page = withTV()
  try {
    await until(() => page.misses && !page.isLoading, 'recordings missed')
    await app.devices.follow()
    const { bar } = page
    page.focus(bar)
    for (let i = 0; i < bar.list.indexOf(bar.elsewhere); i++) page.key('right')
    same(bar.list[bar.at], bar.elsewhere, 'initial remote selection')
    server.says['/UserViews'][0] = { ...library, Name: 'Films' }
    server.lost = []
    await until(() => !page.misses && page.rows.recordings && !page.isLoading, 'recordings recovered')
    assert.equal(app.libraries[0].Name, 'Films')
    same(page.line, page.bar, 'new bar has focus')
    same(page.bar.list[page.bar.at], page.bar.elsewhere, 'Playing on Phone remains selected')
  } finally { finish() }
})
test('after hiding a lost row a different row can still recover with its new cutoff', async () => {
  const page = withTV()
  try {
    await until(() => page.misses && !page.isLoading, 'recordings missed')
    assert.equal(page.patches, 1)
    const focus = page.line
    server.lost = ['/Shows/NextUp']
    setPref('homeSections', ['continueWatching'])
    setPref('nextUpDays', 30)
    const recent = () => server.asked.filter(x => x.includes('/Shows/NextUp') && Math.abs(Date.now() - new Date(new URL(x, account.base).searchParams.get('nextUpDateCutoff')).getTime() - 30 * 86400000) < 60000)
    await until(() => recent().length && !page.isLoading, 'changed cutoff replied')
    server.lost = []
    server.says['/Shows/NextUp'] = movies(2,900)
    await wait(2150)
    assert.equal(server.count('/LiveTv/Recordings'), 1, 'hidden row stayed hidden')
    same(page.line, focus, 'selection stayed intact')
    assert.equal(recent().length, 2, 'Next up retried once using current cutoff')
    assert.equal(page.rows.next.items[0].Id, 'm900')
    assert.equal(page.misses, 0)
  } finally { finish() }
})
test('a season retry due when the title is closed does not call the server after leaving', async () => {
  begin(null)
  start(new Page())
  try {
    const page = open(new TitlePage(show()))
    await until(() => page.row, 'first season')
    server.lost = ['seasonId=s2']
    page.seasons.list[1].run()
    await until(() => page.row.misses && page.row.retrying, 'second season scheduled')
    await until(() => !page.row.retrying, 'retry timer fired')
    assert.equal(server.count('seasonId=s2'), 1)
    close()
    server.lost = []
    await wait(300)
    assert.equal(server.count('seasonId=s2'), 1, 'no late request for closed title')
  } finally { finish() }
})

test('a library stays selected when a library before it is hidden or inserted', async () => {
  const page = withTV()
  try {
    await until(() => page.misses && !page.isLoading, 'recordings missed')
    page.focus(page.bar)
    page.key('right')
    page.key('right')
    const label = () => page.bar.list[page.bar.at].el.firstChild.words
    assert.equal(label(), 'Live')
    setPref('hiddenLibraries.lib', true)
    assert.equal(label(), 'Live')
    setPref('hiddenLibraries.lib', false)
    assert.equal(label(), 'Live')
    server.says['/UserViews'] = [server.says['/UserViews'][1], library]
    server.lost = []
    await page.load(true)
    assert.equal(label(), 'Live')
    assert.equal(page.bar.at, 1)
  } finally { finish() }
})

test('a late answer for the old Home settings cannot replace the new rows or their copy', async () => {
  const page = withTV()
  let release
  try {
    await until(() => page.misses && !page.isLoading, 'recordings missed')
    const fetchNext = app.client.nextUp.bind(app.client)
    app.client.nextUp = (id, options) => options && options.days === 365 ? new Promise((resolve) => { release = resolve }) : fetchNext(id, options)
    server.lost = []
    const old = page.load()
    await until(() => release, 'the old request')
    server.says['/Shows/NextUp'] = movies(2, 900)
    setPref('homeSections', ['continueWatching'])
    setPref('nextUpDays', 30)
    await until(() => page.rows.next.items[0].Id === 'm900' && !page.isLoading, 'the new Home request finishes first')
    assert.equal(page.rows.next.items[0].Id, 'm900')
    release(movies(2, 800))
    await old
    assert.equal(page.rows.next.items[0].Id, 'm900')
    assert.equal(read(`page home ${account.user}`).next[0].Id, 'm900')
    assert.equal(page.misses, 0)
    assert.equal(page.rows.recordings, undefined)
  } finally { if (release) release([]); finish() }
})

test('a season waits for the title to be visible again after a film or sleep', async () => {
  for (const away of ['film', 'sleep', 'menu']) {
    begin(null)
    start(new Page())
    try {
      const page = open(new TitlePage(show()))
      await until(() => page.row, 'a season')
      page.seasons.list[1].run()
      if (away === 'film') app.player = {}
      else if (away === 'sleep') document.hidden = true
      else open(new Page())
      await wait(250)
      assert.equal(server.count('seasonId=s2'), 0, away)
      app.player = null
      document.hidden = false
      if (away === 'menu') close()
      else page.shown(false)
      await until(() => page.row.items[0] && page.row.items[0].Id === 'm20', 'the chosen season on return')
      assert.equal(server.count('seasonId=s2'), 1, away)
    } finally { app.player = null; document.hidden = false; finish() }
  }
})

test('an earlier server check cannot use up the first retry for the new choices', async () => {
  begin(null)
  const page = new Page()
  start(page)
  let answer
  app.client.info = () => new Promise((resolve) => { answer = resolve })
  const delayed = retry(page, Object.assign(new ServerError(0), { since: Date.now() - 20000 }), () => {})
  startOver(page)
  await retry(page, SHORT, () => {})
  answer({})
  await delayed
  assert.equal(page.patches, 1)
  startOver(page)
})

test('leaving while the stored season is drawn stops its refresh', async () => {
  begin(null)
  start(new Page())
  try {
    const page = open(new TitlePage(show()))
    await until(() => page.row, 'the first season')
    const pick = (index) => page.seasons.list[index].run()
    pick(1)
    await until(() => page.filled === 's2', 'the second season')
    pick(0)
    await until(() => page.filled === 's1', 'the first season again')
    assert.equal(server.count('seasonId=s2'), 1)
    const fill = page.fillEpisodes.bind(page)
    page.fillEpisodes = (list) => { fill(list); if (page.season === 's2') close() }
    pick(1)
    await until(() => !app.pages.includes(page), 'left after seeing the copy')
    await wait(120)
    assert.equal(server.count('seasonId=s2'), 1)
  } finally { finish() }
})
