// What's asked for first while someone goes down a list or along rows.
import test, { mock } from 'node:test'
import assert from 'node:assert/strict'
import { pictures } from './setup.mjs'
const { app, open, start, useAccount } = await import('../src/app.js')
const art = await import('../src/art.js')
const { LibraryPage, SearchPage } = await import('../src/pages.js')
const { TitlePage } = await import('../src/title.js')
const { Menu, Page, Row } = await import('../src/ui.js')

// The clock only goes on when a test says so.
mock.timers.enable({ apis: ['setTimeout', 'setInterval', 'Date'], now: 1e12 })
const settled = () => new Promise((resolve) => setImmediate(resolve))
async function pass(ms) { for (let i = 0; i < ms; i += 10) { mock.timers.tick(10); await settled() } }

// Every test has a user and pictures of its own. What was here before wouldn't have to wait.
let run = 0
const account = () => ({ base: 'http://server', user: `user${run}`, token: 't', version: '12.1.0', userName: 'Someone' })
const film = (i, Type = 'Movie') => ({ Id: `m${i}`, Name: `Film ${i}`, Type, ImageTags: { Primary: `p${run}` } })
const range = (from, to) => Array.from({ length: to - from }, (x, i) => `m${from + i}`)

/** A server with a list of films. Answers to what matches `held` wait until `let` is called. */
function server(count, type) {
  const waiting = [], kept = { asked: [], held: null, let: () => { kept.held = null; waiting.splice(0).forEach((go) => go()) } }
  globalThis.fetch = (url, { method } = {}) => new Promise((resolve) => {
    const path = url.replace('http://server', ''), from = +(path.match(/startIndex=(\d+)/) || [0, 0])[1], id = (path.match(/^\/Items\/(m\d+)\?/) || [])[1]
    const value = path.startsWith('/Items?') ? { Items: Array.from({ length: Math.max(0, Math.min(100, count - from)) }, (x, i) => film(from + i, type)), TotalRecordCount: count } : id ? Object.assign(film(id.slice(1), type), { People: [{ Id: `cast${id}`, Name: 'Someone', Type: 'Actor', PrimaryImageTag: `p${run}` }] }) : { Items: [] }
    const go = () => resolve({ ok: true, text: async () => JSON.stringify(value) })
    // What's on elsewhere is asked for now and then, whatever this page is up to.
    if (path !== '/Sessions') kept.asked.push(path)
    if (kept.held && kept.held.test(path)) waiting.push(go); else go()
  })
  /** The pages of the list that were asked for, the titles, and those of which the rest was asked for as well. */
  kept.pages = () => kept.asked.filter((x) => x.startsWith('/Items?')).map((x) => +x.match(/startIndex=(\d+)/)[1] / 100)
  kept.titles = () => kept.asked.map((x) => (x.match(/^\/Items\/(m\d+)\?/) || [])[1]).filter(Boolean)
  kept.wholes = () => kept.asked.map((x) => (x.match(/^\/Items\/(m\d+)\/Similar/) || [])[1]).filter(Boolean)
  return kept
}

// Pictures come when a test says so, too.
const idOf = (x) => x.src.match(/(\w+)(\.jpg|\/Images)/)[1]
const loading = () => pictures.filter((x) => x.src && !x.isDone)
const come = (list, how = 'onload') => list.forEach((x) => { x.isDone = true; x[how]() })
/** Until nothing loads anymore. Gives what came, in the order it was asked for. */
async function comeAll() { const all = []; for (let list; (list = loading()).length; await pass(10)) { all.push(...list.map(idOf)); come(list) } return all }
function clean() { run++; pictures.length = 0; useAccount(account()) }

/** A library whose first screen is there. */
async function library(count, type) {
  clean()
  const kept = server(count, type), page = new LibraryPage({ Id: 'lib', Name: 'Films', CollectionType: type ? 'homevideos' : 'movies' })
  start(page)
  await pass(100)
  await comeAll()
  await pass(1000)
  await comeAll()
  return { page, kept }
}
async function hold(page, rows, key = 'down') {
  art.pause('held', true)
  for (let i = 0; i < rows; i++) { page.key(key); await pass(100) }
  art.pause('held', false)
}
const end = async () => { start(new Page()); await comeAll(); useAccount(null) }

test('once a held button is let go the posters on the screen load first, and the others after them', async () => {
  const { page } = await library(100)
  pictures.length = 0
  await hold(page, 10)
  // Two rows are on the screen, and the two that have just left it are still drawn.
  assert.ok(page.grid.cards.has(48))
  assert.deepEqual(loading().map(idOf), range(60, 70))
  come(loading().slice(0, 3))
  assert.deepEqual(loading().map(idOf).slice(7), ['m70', 'm71', 'm48'])
  // One that fails makes room like any other.
  come(loading().slice(0, 1), 'onerror')
  assert.equal(loading().length, 10)
  await comeAll()
  await pass(200)
  await comeAll()
  // In the end nobody is left out.
  assert.deepEqual(Array.from(page.grid.cards.keys()).sort((a, b) => a - b), Array.from({ length: 36 }, (x, i) => 48 + i))
  assert.ok(Array.from(page.grid.cards.values()).every((el) => el.firstChild.isHere))
  await end()
})

test('where three rows fit on the screen, all three go first', async () => {
  const { page } = await library(100, 'Video')
  pictures.length = 0
  await hold(page, 10)
  assert.equal(page.grid.columns, 3)
  assert.deepEqual(loading().map(idOf).slice(0, 9), range(30, 39))
  await end()
})

test('when focus goes on, what loads already goes on and the new row is next', async () => {
  const { page } = await library(100)
  pictures.length = 0
  await hold(page, 10)
  const before = loading().map(idOf)
  page.key('down')
  await pass(20)
  assert.deepEqual(loading().map(idOf), before)
  come(loading().slice(0, 1))
  assert.equal(idOf(loading()[9]), 'm70')
  come(loading().slice(0, 2))
  assert.deepEqual(loading().map(idOf).slice(8), ['m71', 'm72'])
  await end()
})

test('in rows, too, what\u2019s on the screen loads first', async () => {
  clean()
  const card = (x) => ({ picture: `http://server/${x.Id}.jpg`, title: x.Name, line: '' })
  const page = new Page(), rows = ['a', 'b', 'c', 'd', 'e'].map((name) => page.add(new Row({ items: Array.from({ length: 20 }, (x, i) => ({ Id: `${name}${i}`, Name: name })), shape: 'poster', draw: card, sleeps: true, open() {} })))
  rows.forEach((row, i) => { row.el.offsetTop = 152 + i * 571; row.el.offsetHeight = 537 })
  start(page)
  art.pause('held', true)
  for (let i = 0; i < 3; i++) { page.key('down'); await pass(100) }
  art.pause('held', false)
  // Seven cards of the fourth row are on the screen, and those of the one under it.
  assert.deepEqual(loading().map(idOf), Array.from({ length: 7 }, (x, i) => `d${i}`).concat(['e0', 'e1', 'e2']))
  // Those of a page that opens over it go before the rest of them.
  const over = new Page()
  over.add(new Row({ items: [{ Id: 'over1', Name: '' }, { Id: 'over2', Name: '' }], shape: 'poster', draw: card, open() {} }))
  open(over)
  await pass(60)
  come(loading().slice(0, 2))
  assert.deepEqual(loading().map(idOf).slice(8), ['over1', 'over2'])
  await end()
})

test('on a title\u2019s page the rows that someone went to load first', async () => {
  clean()
  const kept = server(0), page = new TitlePage(film(0), { season: 's' }), people = Array.from({ length: 30 }, (x, i) => ({ Id: `cast${i}`, Name: `Cast ${i}`, Type: 'Actor', PrimaryImageTag: `p${run}` }))
  kept.held = /./
  art.pause('held', true)
  start(page)
  page.show({ item: Object.assign(film(0), { People: people }), seasons: [], upNext: null, season: null, episodes: [], similar: Array.from({ length: 16 }, (x, i) => film(i + 1)), extras: [] })
  await pass(20)
  page.cast.el.offsetTop = 1300
  page.cast.el.offsetHeight = 537
  await pass(130)
  page.similar.el.offsetTop = 1871
  page.similar.el.offsetHeight = 537
  page.places.clear()
  page.key('down')
  await pass(600)
  page.key('down')
  await pass(100)
  art.pause('held', false)
  // The cast has left the screen by then.
  assert.equal(page.line, page.similar)
  assert.deepEqual(loading().map(idOf).slice(0, 7), range(1, 8))
  await end()
})

test('what OK needs of a title is asked for at once, and the rest once every poster is there', async () => {
  const { page, kept } = await library(100)
  pictures.length = 0
  kept.asked.length = 0
  await hold(page, 10)
  await pass(100)
  assert.deepEqual(kept.titles(), ['m60'])
  assert.equal(kept.asked.filter((x) => x.startsWith('/Items/m60/PlaybackInfo')).length, 1)
  assert.equal(kept.asked.length, 2)
  // Whether a poster came or couldn\u2019t be had makes no difference.
  for (let list; (list = loading().filter((x) => idOf(x) !== 'm60')).length; await pass(10)) come(list)
  await pass(200)
  assert.equal(kept.asked.length, 2)
  come(loading(), 'onerror')
  await pass(60)
  assert.deepEqual(kept.wholes(), ['m60'])
  // The answers from before are used.
  assert.deepEqual(kept.titles(), ['m60'])
  await end()
})

test('a show\u2019s page needs more, and all of it is asked for at once', async () => {
  const { page, kept } = await library(100, 'Series')
  kept.asked.length = 0
  await hold(page, 10)
  await pass(100)
  assert.ok(loading().length)
  assert.deepEqual(kept.titles(), ['m60'])
  assert.ok(kept.asked.some((x) => x.startsWith('/Shows/m60/Seasons')))
  const { length } = kept.asked
  await comeAll()
  await pass(100)
  assert.equal(kept.asked.length, length)
  await end()
})

test('a poster that never comes doesn\u2019t keep the rest of a title waiting for good', async () => {
  const { page, kept } = await library(100)
  kept.asked.length = 0
  await hold(page, 10)
  page.key('down')
  await pass(2000)
  assert.deepEqual(kept.wholes(), [])
  await pass(2000)
  // What was only passed isn\u2019t asked for.
  assert.ok(kept.wholes().includes('m66'))
  assert.ok(!kept.wholes().includes('m60'))
  await end()
})

test('posters that were given up on the way don\u2019t count', async () => {
  const { page, kept } = await library(100)
  await hold(page, 10)
  await hold(page, 5)
  await hold(page, 5, 'up')
  assert.equal(page.grid.at, 60)
  await comeAll()
  await pass(200)
  assert.equal(kept.wholes().pop(), 'm60')
  await end()
})

test('OK opens a title at once, however many posters are missing', async () => {
  const { page, kept } = await library(100)
  kept.asked.length = 0
  await hold(page, 10)
  page.key('ok')
  await settled()
  assert.deepEqual(kept.titles(), ['m60'])
  assert.equal(app.pages[1].item.Id, 'm60')
  await end()
})

test('in a long list the next titles are asked for before a held button gets there', async () => {
  const { page, kept } = await library(3000)
  assert.deepEqual(kept.pages(), [0])
  kept.held = /^\/Items\?/
  for (let row = 0; row < 6; row++) { page.key('down'); await pass(20) }
  assert.deepEqual(kept.pages(), [0])
  page.key('down')
  await pass(20)
  assert.deepEqual(kept.pages(), [0, 1])
  // It takes a while, and is asked for only once.
  for (let row = 0; row < 5; row++) { page.key('down'); await pass(20) }
  assert.deepEqual(kept.pages(), [0, 1])
  kept.let()
  await pass(20)
  for (let row = 0; row < 40; row++) { page.key('down'); await pass(20); assert.ok(page.grid.items[page.grid.at], `nothing at ${page.grid.at}`) }
  assert.deepEqual(kept.pages(), [0, 1, 2, 3])
  await end()
})

/** Search as it opens, with the rows of a TV's page: one under the other, each where the ones above it leave it, and nowhere while the page is hidden. */
async function searched(...found) {
  clean()
  const kept = server(0), answer = globalThis.fetch
  kept.found = found
  globalThis.fetch = (url, options) => {
    const name = { Movie: 'Movies', Series: 'Shows' }[(url.match(/includeItemTypes=(\w+)&/) || [])[1]]
    if (!/searchTerm=/.test(url) || !name) return answer(url, options)
    return Promise.resolve({ ok: true, status: 200, text: async () => JSON.stringify({ Items: kept.found.includes(name) ? Array.from({ length: 20 }, (x, i) => Object.assign(film(i), { Id: `${name}${i}` })) : [] }) })
  }
  const page = new SearchPage(), { insertBefore } = page.scroll, isHidden = () => document.documentElement.classList.contains('plays')
  page.scroll.insertBefore = function (el, before) {
    const rows = () => this.children.filter((x) => x.className === 'row')
    if (el.className === 'row') Object.defineProperties(el, { offsetTop: { configurable: true, get: () => (isHidden() ? 0 : 290 + 571 * rows().indexOf(el)) }, offsetHeight: { configurable: true, get: () => (isHidden() ? 0 : 537) } })
    return insertBefore.call(this, el, before)
  }
  page.input.el.focus = page.input.el.blur = () => {}
  start(page)
  await pass(100)
  await page.find('a')
  await pass(1000)
  return { page, kept }
}

test('when a row goes, the ones under it are where they are then', async () => {
  const { page, kept } = await searched('Movies', 'Shows')
  // The first row's posters are on their way, and more than ten wait: the end of that row, and the one under it.
  assert.deepEqual(loading().map(idOf), Array.from({ length: 10 }, (x, i) => `Movies${i}`))
  assert.ok(page.rows.Shows.cards.size > 9)
  kept.found = ['Shows']
  await page.find('ab')
  assert.equal(page.rows.Movies, undefined)
  assert.ok(loading().filter((x) => /^Shows/.test(idOf(x))).length >= 7)
  page.key('down')
  assert.equal(page.line, page.rows.Shows)
  // It's right under the field, so the page has no need to move.
  assert.equal(page.y, 0)
  await end()
})

test('a picture that\u2019s asked for while a film plays doesn\u2019t leave its row in the wrong place', async () => {
  const { page } = await searched('Movies', 'Shows')
  page.key('down')
  await pass(20)
  page.places.clear()
  document.documentElement.classList.add('plays')
  await comeAll()
  document.documentElement.classList.remove('plays')
  page.key('down')
  assert.equal(page.line, page.rows.Shows)
  assert.equal(page.y, 861 - 96)
  await end()
})

test('behind a menu the posters on the screen still load first, and come out of their blur', async () => {
  const { page } = await library(100)
  pictures.length = 0
  art.pause('held', true)
  for (let i = 0; i < 10; i++) { page.key('down'); await pass(100) }
  open(new Menu('Film 60', '', [['Open', () => {}]], () => {}))
  art.pause('held', false)
  await pass(60)
  assert.deepEqual(loading().map(idOf), range(60, 70))
  const [first] = loading()
  come([first])
  assert.ok(!first.classList.contains('now'))
  await pass(500)
  assert.ok(first.classList.contains('on') && !first.classList.contains('now'))
  await end()
})

test('nothing more of a title is asked for once a film plays', async () => {
  const { page, kept } = await library(100)
  kept.asked.length = 0
  await hold(page, 10)
  await pass(100)
  assert.equal(kept.asked.length, 2)
  // OK plays it while its posters are still on their way.
  app.player = {}
  await comeAll()
  await pass(4000)
  assert.equal(kept.asked.length, 2)
  app.player = null
  // Or once they're there: then neither its cast nor the next title is needed.
  await hold(page, 1)
  kept.held = /Similar/
  await comeAll()
  await pass(200)
  assert.deepEqual(kept.wholes(), ['m66'])
  app.player = {}
  const { length } = kept.asked
  pictures.length = 0
  kept.let()
  await pass(1000)
  assert.equal(kept.asked.length, length)
  assert.deepEqual(pictures.map(idOf).filter((x) => /^cast/.test(x)), [])
  app.player = null
  await end()
})
