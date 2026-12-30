// The home page and search while one of their requests takes long or fails.
import test from 'node:test'
import assert from 'node:assert/strict'
import { wait } from './setup.mjs'
const { app, changed, start, useAccount } = await import('../src/app.js')
const { HomePage, SearchPage } = await import('../src/pages.js')
const { SignInPage } = await import('../src/signin.js')
const { Message, Page } = await import('../src/ui.js')
const { forgetPages, read, remove, write } = await import('../src/store.js')

const account = { base: 'http://server', user: '12345678', token: 't', version: '12.1.0', userName: 'Someone' }
// Lines are as high as on a TV, and nowhere while the page is hidden.
let isHidden = false
const { add } = Page.prototype
Page.prototype.add = function (line, before) {
  const { el } = line, high = (x) => (/row/.test(x.className) ? 474 : 152)
  Object.defineProperty(el, 'offsetHeight', { get: () => (isHidden ? 0 : high(el) - 34) })
  Object.defineProperty(el, 'offsetTop', { get: () => (isHidden || !el.parentNode ? 0 : el.parentNode.children.slice(0, el.parentNode.children.indexOf(el)).reduce((sum, x) => sum + high(x), 0)), set() {} })
  return add.call(this, line, before)
}
/** Where the line with focus is on the screen. */
const place = (page) => page.line.el.offsetTop - page.y
/** Going along the row moves nothing up or down. */
function staysPut(page) { const at = place(page); page.key('right'); page.key('left'); assert.equal(place(page), at) }

const LIBRARIES = [{ Id: 'films', Name: 'Films', CollectionType: 'movies' }, { Id: 'shows', Name: 'Shows', CollectionType: 'tvshows' }]
// With a picture of their own, so that nobody looks for one.
const ImageTags = { Primary: 'p' }
const film = (Id) => ({ Id, Name: Id, Type: 'Movie', ImageTags, RunTimeTicks: 1e10, UserData: { PlaybackPositionTicks: 5e9 } }), show = (Id) => ({ Id, Name: Id, Type: 'Series', ImageTags })
const episode = (Id, n) => ({ Id, Name: Id, Type: 'Episode', ImageTags, SeriesId: 'show', ParentIndexNumber: 1, IndexNumber: n })
const PATHS = { views: /UserViews|\/Views/, resume: /Resume/, next: /NextUp/, films: /parentId=films&.*sortBy=DateCreated/, shows: /parentId=shows&.*sortBy=DateLast/, live: /LiveTv/, movies: /searchTerm=.*=Movie&/, series: /searchTerm=.*=Series&/, episodes: /searchTerm=.*=Episode&/, people: /Persons/, sets: /searchTerm=.*=BoxSet&/, videos: /searchTerm=.*=MusicVideo/ }

/** A server that answers with a list, fails with a number, and keeps everything named in `held` waiting until `let` lets it go. */
function server(answers, held = []) {
  const waiting = [], asked = []
  const answer = ({ name, path, resolve }) => { const value = typeof answers[name] === 'function' ? answers[name](path) : answers[name] || []; resolve(typeof value === 'number' ? { ok: false, status: value, text: async () => '' } : { ok: true, text: async () => JSON.stringify({ Items: value }) }) }
  globalThis.fetch = (path, { method } = {}) => new Promise((resolve) => {
    const name = method === 'GET' ? Object.keys(PATHS).find((x) => PATHS[x].test(path)) : 'sent', request = { name, path, resolve }
    asked.push(name)
    if (held.includes(name)) waiting.push(request); else answer(request)
  })
  return { answers, asked, held, let: (name, value) => { if (value !== undefined) answers[name] = value; held.splice(0, held.length, ...held.filter((x) => x !== name)); waiting.filter((x) => x.name === name).forEach(answer) }, drop: (path) => waiting.filter((x) => x.path.includes(path)).forEach(answer) }
}
/** Waits for as long as it takes. These run beside a lot of other work. */
async function until(is, what) { for (const end = Date.now() + 20000; !is();) { if (Date.now() > end) assert.fail(`never ${what}`); await wait(5) } }
const settled = () => wait(0)
const ids = (page, row) => (page.rows[row] ? page.rows[row].items.map((x) => x.Id) : [])
const said = (page) => { const el = page.note || page.message; return el ? el.children.map((x) => x.words).join('') : undefined }
/** The rows from top to bottom, by the names the page has for them. */
const order = (page) => page.lines.map((line) => Object.keys(page.rows).find((x) => page.rows[x] === line)).filter(Boolean)
const saved = () => read(`page home ${account.user}`)

function begin(copy) {
  forgetPages()
  for (const page of ['views', 'home', 'recent', 'suggestions']) remove(`page ${page} ${account.user}`)
  remove(`remembered ${account.user}`)
  if (copy) { write(`page views ${account.user}`, LIBRARIES); write(`page home ${account.user}`, copy) }
  useAccount(account)
  changed()
}
function home(copy) {
  begin(copy)
  const page = new HomePage()
  page.told = 0
  const { show } = page
  page.show = (...x) => { page.told++; show.apply(page, x) }
  start(page)
  return page
}
const end = (page) => { page.hidden(); start(new SignInPage()); useAccount(null) }
const ALL = () => ({ views: LIBRARIES, resume: [film('r')], next: [episode('e2', 2)], films: [film('f1'), film('f2')], shows: [show('s')] })
const COPY = () => ({ resume: [film('r')], next: [episode('e1', 1)], shelves: [{ id: 'films', name: 'Films', items: [film('f1')] }, { id: 'shows', name: 'Shows', items: [show('old')] }] })

test('home comes in one go when everything answers in time', async () => {
  const names = ['resume', 'next', 'films', 'shows'], kept = server(ALL(), names.slice()), page = home()
  await until(() => names.every((x) => kept.asked.includes(x)), 'asked')
  names.forEach((x) => kept.let(x))
  await until(() => !page.isLoading, 'done')
  assert.equal(page.told, 1)
  assert.deepEqual(order(page), ['resume', 'next', 'films', 'shows'])
  assert.deepEqual(kept.asked.filter((x) => names.includes(x)).sort(), names.slice().sort())
  end(page)
})

for (const late of ['resume', 'next', 'films', 'shows']) {
  test(`home doesn’t wait for ${late}, which comes into its own place`, async () => {
    const kept = server(ALL(), [late]), page = home(), others = ['resume', 'next', 'films', 'shows'].filter((x) => x !== late)
    await until(() => order(page).length, 'anything on the page')
    assert.deepEqual(order(page), others)
    const line = page.rows[others[0]]
    assert.equal(page.line, line)
    kept.let(late)
    await until(() => !page.isLoading, 'done')
    assert.deepEqual(order(page), ['resume', 'next', 'films', 'shows'])
    // The same row has focus, with everything above it still on the screen.
    assert.equal(page.line, line)
    assert.equal(page.y, 0)
    staysPut(page)
    end(page)
  })
}

test('the row someone is in is where going to it would put it when others above it come, go or change places, also behind a video', async () => {
  const kept = server(Object.assign(ALL(), { next: [] }), ['resume']), page = home()
  await until(() => page.rows.shows, 'the shows')
  page.focus(page.rows.shows)
  // With one row above it, it fits on the screen along with the bar.
  assert.equal(place(page), 626)
  const steady = async (rows, at = 96) => { await until(() => !page.isLoading, 'done'); assert.deepEqual(order(page), rows); assert.equal(page.line, page.rows.shows); assert.equal(place(page), at); staysPut(page) }
  kept.let('resume')
  await steady(['resume', 'films', 'shows'])
  Object.assign(kept.answers, { resume: [], next: [episode('e2', 2)] })
  page.load()
  await steady(['next', 'films', 'shows'])
  kept.answers.next = []
  page.load()
  await steady(['films', 'shows'], 626)
  Object.assign(kept.answers, { resume: [film('r')], next: [episode('e2', 2)] })
  isHidden = true
  page.load()
  await until(() => !page.isLoading, 'done')
  isHidden = false
  page.shown(false)
  await steady(['resume', 'next', 'films', 'shows'])
  end(page)
})

test('a row that can’t be fetched stays as it was, and the others are new', async () => {
  const kept = server(Object.assign(ALL(), { films: 500, resume: 503 })), page = home(COPY())
  await until(() => !page.isLoading, 'done')
  assert.deepEqual([ids(page, 'resume'), ids(page, 'next'), ids(page, 'films'), ids(page, 'shows')], [['r'], ['e2'], ['f1'], ['s']])
  assert.deepEqual(saved().shelves.map((x) => [x.id, x.items.length]), [['films', 1], ['shows', 1]])
  kept.answers.films = ALL().films
  kept.answers.resume = []
  await page.load()
  // The last film was watched to its end elsewhere, so that row is really empty now.
  assert.deepEqual(order(page), ['next', 'films', 'shows'])
  assert.deepEqual(ids(page, 'films'), ['f1', 'f2'])
  end(page)
})

test('channels stay without what was on when they can’t be fetched', async () => {
  const LIVE = LIBRARIES.concat({ Id: 'tv', Name: 'TV', CollectionType: 'livetv' }), channel = { Id: 'c', Name: 'One', Type: 'TvChannel', ImageTags, CurrentProgram: { Name: 'The news' } }
  const kept = server(Object.assign(ALL(), { views: LIVE, live: [channel] })), page = home()
  await until(() => !page.isLoading, 'done')
  const now = () => page.rows.live.items.map((x) => [x.Name, x.CurrentProgram && x.CurrentProgram.Name])
  assert.deepEqual(now(), [['One', 'The news']])
  kept.answers.live = 500
  await page.load()
  assert.deepEqual(now(), [['One', undefined]])
  end(page)
})

test('a library that’s empty now loses its row, and one that’s gone does too', async () => {
  const page = home(COPY())
  server(Object.assign(ALL(), { films: [], shows: 401, views: LIBRARIES.slice(0, 1) }))
  await until(() => !page.rows.films && !page.rows.shows, 'without them')
  // The server says 401 to a library that someone may no longer see. That says nothing about the sign-in.
  assert.ok(app.client)
  assert.deepEqual(order(page), ['resume', 'next'])
  end(page)
})

test('what was taken out of a row stays out when the row can’t be fetched after that', async () => {
  const kept = server(Object.assign(ALL(), { resume: [film('r'), film('q')] })), page = home()
  await until(() => !page.isLoading && order(page).length === 4, 'done')
  kept.answers.resume = 500
  page.withdraw(page.rows.resume.items[0], 'resume', async () => {})
  assert.deepEqual(ids(page, 'resume'), ['q'])
  await until(() => page.isLoading, 'asked again')
  await until(() => !page.isLoading, 'done')
  assert.deepEqual(ids(page, 'resume'), ['q'])
  kept.answers.resume = [film('q')]
  await page.load(true)
  assert.deepEqual(ids(page, 'resume'), ['q'])
  end(page)
})

test('an episode is in one of the two first rows only, whichever of them comes last', async () => {
  const both = [episode('e1', 1), episode('e2', 2)], kept = server(Object.assign(ALL(), { resume: both.slice(0, 1), next: both }), ['resume']), page = home()
  await until(() => page.rows.next, 'Next up')
  assert.deepEqual(ids(page, 'next'), ['e1', 'e2'])
  kept.let('resume')
  await until(() => page.rows.resume, 'Continue watching')
  assert.deepEqual([ids(page, 'resume'), ids(page, 'next')], [['e1'], ['e2']])
  end(page)
})

test('without the libraries there’s still what’s being watched, and their rows wait for nobody once they’re known', async () => {
  const kept = server(ALL(), ['views', 'resume']), page = home()
  await until(() => order(page).length, 'anything on the page')
  assert.deepEqual(order(page), ['next'])
  kept.let('views')
  await until(() => order(page).length === 3, 'the libraries')
  assert.deepEqual(order(page), ['next', 'films', 'shows'])
  kept.let('resume')
  await until(() => !page.isLoading, 'done')
  assert.deepEqual(order(page), ['resume', 'next', 'films', 'shows'])
  assert.equal(page.line, page.rows.next)
  for (const x of ['resume', 'next', 'films', 'shows']) assert.equal(kept.asked.filter((y) => y === x).length, 1)
  end(page)
})

test('what’s in isn’t kept back for libraries that take long, when nothing else does', async (t) => {
  const { setTimeout } = globalThis
  // The moment that others get is never over here.
  t.after(() => { globalThis.setTimeout = setTimeout })
  globalThis.setTimeout = (work, ms, ...x) => (ms >= 400 && ms <= 800 ? 0 : setTimeout(work, ms, ...x))
  for (const copy of [COPY(), undefined]) {
    const kept = server(ALL(), ['views']), page = home(copy)
    await until(() => ids(page, 'next')[0] === 'e2' && (!copy || ids(page, 'shows')[0] === 's'), 'up to date')
    assert.equal(page.told, copy ? 2 : 1)
    kept.let('views')
    await until(() => !page.isLoading, 'done')
    assert.deepEqual(order(page), ['resume', 'next', 'films', 'shows'])
    end(page)
  }
})

test('home says that there’s nothing only once the libraries are known, and only for as long as that’s so', async () => {
  const kept = server({ views: LIBRARIES }, ['views', 'films']), page = home()
  await until(() => kept.asked.includes('next'), 'asked')
  await wait(900)
  assert.equal(said(page), undefined)
  kept.let('views')
  await until(() => kept.asked.includes('films'), 'asked for the films')
  await wait(900)
  assert.equal(said(page), undefined)
  kept.let('films')
  await until(() => !page.isLoading, 'done')
  assert.equal(said(page), 'This server has nothing to watch yet.')
  kept.answers.films = [film('f1')]
  await page.load()
  assert.deepEqual([said(page), order(page)], [undefined, ['films']])
  end(page)
})

test('home says so when nothing can be fetched, and an expired sign-in ends', async () => {
  server({ views: LIBRARIES, resume: 500, next: 500, films: 500, shows: 500 })
  home()
  await until(() => app.pages[0] instanceof Message, 'said')
  assert.equal(app.pages[0].lines[0].list.length, 2)
  // With a copy there's still something to look at.
  const page = home(COPY())
  await until(() => !page.isLoading, 'done')
  assert.equal(app.pages[0], page)
  assert.deepEqual(order(page), ['resume', 'next', 'films', 'shows'])
  page.hidden()
  server(Object.assign(ALL(), { resume: 401 }))
  home(COPY())
  await until(() => app.pages[0] instanceof SignInPage, 'signed out')
  assert.equal(app.client, null)
})

const FOUND = () => ({ movies: [film('f')], series: [show('s')], episodes: [episode('e1', 1)] })
function search(words) {
  begin()
  const page = new SearchPage()
  page.input.el.focus = page.input.el.blur = () => {}
  start(page)
  return { page, done: page.find(words) }
}

test('search shows what’s found while one kind takes long, and that one comes in above what someone is looking at', async () => {
  const kept = server(FOUND(), ['movies']), { page, done } = search('a')
  await until(() => page.rows.Shows, 'the shows')
  assert.deepEqual(order(page), ['Shows', 'Episodes'])
  page.focus(page.rows.Episodes)
  page.focus(page.rows.Shows)
  kept.let('movies')
  await done
  assert.deepEqual(order(page), ['Movies', 'Shows', 'Episodes'])
  assert.equal(page.line, page.rows.Shows)
  assert.ok(place(page) >= 0 && place(page) + 440 <= 1080)
  staysPut(page)
  end(page)
})

test('rows of a search stay with each letter until they have an answer of their own', async () => {
  const kept = server(FOUND()), { page, done } = search('a')
  await done
  page.focus(page.rows.Shows)
  const rows = Object.assign({}, page.rows), at = place(page)
  kept.held.push('movies', 'people')
  kept.answers.series = [show('s2')]
  const next = page.find('ab')
  await until(() => ids(page, 'Shows')[0] === 's2', 'the new shows')
  assert.deepEqual([order(page), ids(page, 'Movies'), place(page)], [['Movies', 'Shows', 'Episodes'], ['f'], at])
  kept.let('movies', [])
  kept.let('people')
  await next
  assert.deepEqual([order(page), page.line], [['Shows', 'Episodes'], rows.Shows])
  assert.ok(place(page) >= 0)
  staysPut(page)
  end(page)
})

test('someone who’s far along a row keeps their place while the rest comes in, and it starts over for other words', async () => {
  const many = Array.from({ length: 30 }, (x, i) => show(`s${i}`)), kept = server(Object.assign(FOUND(), { series: many }), ['people']), { page, done } = search('a')
  await until(() => page.rows.Shows, 'the shows')
  const row = page.rows.Shows
  page.focus(row)
  for (let i = 0; i < 12; i++) page.key('right')
  page.focus(page.rows.Movies)
  kept.let('people', [show('someone')])
  await done
  assert.ok(page.rows.People)
  assert.equal(row.at, 12)
  await page.find('ab')
  assert.equal(row.at, 0)
  assert.ok(row.cards.has(0), 'drawn')
  end(page)
})

test('search says that there’s nothing only once everything has answered', async () => {
  const kept = server({ series: [] }, ['movies', 'people']), { page, done } = search('a'), shown = []
  const { show } = page
  page.show = (list, words) => { shown.push(words); show.call(page, list, words) }
  await until(() => kept.asked.includes('videos'), 'asked')
  // Longer than it waits before it shows what's in.
  await wait(900)
  kept.let('movies')
  await wait(900)
  assert.deepEqual([shown, said(page)], [[], undefined])
  kept.let('people')
  await done
  assert.equal(said(page), 'Nothing found')
  end(page)
})

test('answers to words that were typed before are left out, and a row someone is in stays until there’s a new one', async () => {
  const kept = server({ movies: (path) => [film(/searchTerm=a&/.test(path) ? 'old' : 'new')], series: [show('s')] }), { page, done } = search('a')
  await done
  page.focus(page.rows.Movies)
  kept.held.push('movies', 'series')
  const between = page.find('ab'), now = page.find('abc')
  kept.drop('searchTerm=ab&')
  await between
  assert.deepEqual([ids(page, 'Movies'), ids(page, 'Shows')], [['old'], ['s']])
  kept.let('series')
  kept.answers.series = [show('s2')]
  await settled()
  await until(() => page.rows.Shows, 'the shows')
  assert.equal(page.line, page.rows.Movies)
  kept.let('movies')
  await now
  assert.deepEqual([ids(page, 'Movies'), page.line], [['new'], page.rows.Movies])
  end(page)
})

test('sign-in retries when the server is away and shows a code once it answers', async t => {
  const page = new SignInPage(), paths = []
  t.mock.method(globalThis, 'fetch', async url => {
    paths.push(new URL(url).pathname)
    if (paths.length === 1) throw new Error('offline')
    return { ok: true, text: async () => paths.length === 2 ? 'true' : '{"Code":"123456","Secret":"test"}' }
  })
  const asking = page.ask({ base: account.base, name: 'Jellyfin' })
  await wait(5)
  assert.match(page.words.firstChild.words, /isn’t answering/)
  await until(() => page.code.firstChild?.words === '123 456', 'received a sign-in code')
  page.hidden()
  await asking
  assert.deepEqual(paths, ['/QuickConnect/Enabled', '/QuickConnect/Enabled', '/QuickConnect/Initiate'])
})

test('sign-in respects a server that has turned Quick Connect off', async t => {
  const page = new SignInPage()
  t.mock.method(globalThis, 'fetch', async () => ({ ok: true, text: async () => 'false' }))
  await page.ask({ base: account.base })
  assert.match(page.words.firstChild.words, /Quick Connect is off/)
  assert.equal(page.code.firstChild, null)
  page.hidden()
})
