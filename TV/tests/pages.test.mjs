import test from 'node:test'
import assert from 'node:assert/strict'
import { FakePlane, pictures, wait } from './setup.mjs'
const { app, changed, close, load, start, useAccount } = await import('../src/app.js')
const art = await import('../src/art.js')
const { buildLibraries, HomePage, LibraryPage, SearchPage } = await import('../src/pages.js')
const { titleData, TitlePage } = await import('../src/title.js')
const { Page, picture, Row, Grid } = await import('../src/ui.js')
const { dots } = await import('../src/blur.js')
const { trim } = await import('../src/api.js')
const player = await import('../src/player.js')
const remembered = await import('../src/remembered.js')
const { remove, write } = await import('../src/store.js')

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
  const asked = answer({ '/UserViews': () => ({ Items: [library] }), '/Items?': () => ({ Items: movies(9) }) }, 20)
  const page = new HomePage()
  start(page)
  assert.equal(page.rows.lib.items.length, 8)
  await wait(50)
  assert.ok(asked.includes('GET /UserViews') && asked.includes('GET /Items'))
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

/** Every page is open and everything that was asked for is here, so nothing is in the way of what comes next. */
const settle = async () => { await wait(60); while (pictures.length) { const one = pictures.shift(); if (one.src && one.onload) one.onload() } }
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
    // Nothing that was replaced is left behind.
    const left = [...new Set(drawn.map((x) => x.parentNode))].flatMap((x) => x.children)
    assert.equal(left.length, drawn.length)
    assert.ok(left.every((x) => drawn.includes(x)))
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

const DIGITS = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz#$%*+,-.:;=?@[]^_{|}~'
const encode = (n, length) => Array.from({ length }, (x, i) => DIGITS[Math.floor(n / 83 ** (length - 1 - i)) % 83]).join('')
test('a blur has the colours the server says', () => {
  // One part is one colour all over.
  const plain = dots(encode(0, 1) + encode(0, 1) + encode(0xc86432, 4), 4)
  assert.equal(plain.length, 64)
  for (let i = 0; i < 64; i += 4) assert.ok(Math.abs(plain[i] - 200) < 3 && Math.abs(plain[i + 1] - 100) < 3 && Math.abs(plain[i + 2] - 50) < 3 && plain[i + 3] === 255)
  // Two across, the second as strong as it goes in red: bright on the left, dark on the right.
  const wave = dots(encode(1, 1) + encode(82, 1) + encode(0x808080, 4) + encode(18 * 361 + 9 * 19 + 9, 2), 8)
  assert.ok(wave[0] > wave[7 * 4] + 100)
  assert.equal(wave[1], wave[7 * 4 + 1])
  for (const broken of [undefined, '', 'abc', 'LEHV6nWB2yk8pyo0adR*.7kCMdn', 'é'.repeat(6)]) assert.equal(dots(broken, 4), null)
})

test('a picture starts as its blur, and the blur stays under it', async () => {
  useAccount(account)
  await settle()
  const item = trim({ Id: 'x', Name: 'X', Type: 'Movie', MediaSources: [{}], ImageTags: { Primary: 'tag' }, ImageBlurHashes: { Primary: { tag: encode(0, 2) + encode(0xc86432, 4) }, Logo: { other: 'x' } } })
  assert.deepEqual([item.MediaSources, item.ImageBlurHashes.Logo], [undefined, undefined])
  const el = picture(art.poster(item, 268), 268, 'X')
  assert.deepEqual(el.children.map((x) => x.tagName), ['CANVAS', 'IMG'])
  // Without one there's just the picture, and the name when even that fails.
  const other = picture(art.poster({ Id: 'y', Type: 'Movie', ImageTags: { Primary: 'z' } }, 268), 268, 'Y')
  assert.deepEqual(other.children.map((x) => x.tagName), ['IMG'])
  pictures.find((x) => /\/y\//.test(x.src)).onerror()
  assert.deepEqual(other.children.map((x) => x.tagName), ['B'])
  el.cancel()
})

test('nothing is asked for while a button is held, and what was passed isn\u2019t asked for at all', async () => {
  await settle()
  art.pause('held', true)
  const cancel = Array.from({ length: 6 }, (x, i) => art.load(new Image(), `http://server/held/${i}`, () => {}, () => {}))
  assert.equal(pictures.length, 0)
  for (const stop of cancel.slice(0, 4)) stop()
  art.pause('held', false)
  assert.deepEqual(pictures.map((x) => x.src), ['http://server/held/4', 'http://server/held/5'])
  for (const stop of cancel) stop()
})

test('rows further down are drawn when focus comes near', async () => {
  const page = new Page(), make = () => page.add(new Row({ items: movies(9), shape: 'poster', draw: card, sleeps: true, open() {} })), rows = [make(), make(), make(), make()]
  start(page)
  assert.deepEqual(rows.map((x) => x.cards.size > 0), [true, true, false, false])
  page.key('down')
  assert.deepEqual(rows.map((x) => x.cards.size > 0), [true, true, true, false])
  // The others come by themselves.
  await wait(700)
  assert.ok(rows[3].cards.size > 0)
})

test('a library\u2019s page is made once, and starts at the top each time', async () => {
  const libraries = ['c', 'd'].map((x) => ({ Id: x, Name: x, CollectionType: 'movies' }))
  write(`page views ${account.user}`, libraries)
  useAccount(account)
  answer({ '/UserViews': () => ({ Items: libraries }), '/Items?': () => ({ Items: movies(60), TotalRecordCount: 60 }) })
  const home = new HomePage()
  start(home)
  home.bar.list[1].run()
  await wait(40)
  const first = app.pages[1]
  for (let i = 0; i < 5; i++) first.key('down')
  assert.equal(first.grid.at, 30)
  first.bar.list[2].run()
  await wait(40)
  app.pages[1].bar.list[1].run()
  assert.equal(app.pages[1], first)
  assert.equal(first.grid.at, 0)
  assert.ok(first.grid.cards.has(0))
  assert.equal(first.line, first.grid)
  // One that was sorted another way starts over.
  first.pick({ sort: 1 })
  app.pages[1].bar.list[2].run()
  app.pages[1].bar.list[1].run()
  assert.notEqual(app.pages[1], first)
  start(new Page())
  useAccount(null)
})

// A server that keeps what it's told, for one account.
function server({ version = '12.1.0', resume = [], next = [], refuses = false, more = {} } = {}) {
  const kept = { memory: null, resume, next, sent: [], refuses }
  remove(`remembered ${account.user}`)
  for (const page of ['home', 'recent', 'suggestions']) remove(`page ${page} ${account.user}`)
  globalThis.fetch = async (url, { method, body } = {}) => {
    const path = url.replace(account.base, ''), reply = (value) => ({ ok: true, text: async () => (value === undefined ? '' : JSON.stringify(value)) })
    await wait(3)
    if (path.startsWith('/DisplayPreferences/bloom')) {
      if (method === 'GET') return reply({ CustomPrefs: kept.memory ? { bloom: JSON.stringify(kept.memory) } : {} })
      kept.memory = JSON.parse(JSON.parse(body).CustomPrefs.bloom)
      return reply()
    }
    // Getting something ready to play changes nothing.
    if (method !== 'GET' && !path.includes('/PlaybackInfo')) {
      if (kept.refuses) return { ok: false, status: 500, text: async () => '' }
      kept.sent.push([method, path, body && JSON.parse(body)])
      const id = path.split('?')[0].split('/').find((x) => kept.resume.some((y) => y.Id === x))
      kept.resume = kept.resume.filter((x) => x.Id !== id)
      return reply()
    }
    if (/Resume\?/.test(path)) return reply({ Items: kept.resume })
    if (path.startsWith('/Shows/NextUp')) return reply({ Items: kept.next })
    const key = Object.keys(more).find((x) => path.startsWith(x))
    return reply(key ? more[key](path) : { Items: [], TotalRecordCount: 0 })
  }
  useAccount(Object.assign({}, account, { version }))
  app.libraries = []
  changed()
  return kept
}
const film = (id, name = id) => ({ Id: id, Name: name, Type: 'Movie', ProductionYear: 2020, RunTimeTicks: 1e10, UserData: { PlaybackPositionTicks: 5e9 } })
const episode = (id, n) => ({ Id: id, Name: `Part ${n}`, Type: 'Episode', SeriesId: 'show', SeriesName: 'Show', ParentIndexNumber: 1, IndexNumber: n, RunTimeTicks: 1e10, UserData: { PlaybackPositionTicks: 5e9 } })
const shownIn = (page, row) => (page.rows[row] ? page.rows[row].items.map((x) => x.Id) : [])
const choose = (name) => { const menu = app.pages[app.pages.length - 1], line = menu.lines.find((x) => x.list[0].el.children.some((y) => y.words === name)); assert.ok(line, name); line.list[0].run() }

for (const version of ['12.1.0', '10.8.10']) {
  test(`something can leave Continue watching without being marked as watched, on ${version}`, async () => {
    // 10.8 lists a title once for each file of it that was started.
    const kept = server({ version, resume: version === '10.8.10' ? [film('a', 'Dune'), film('a2', 'Dune'), film('b')] : [film('a', 'Dune'), film('b')] })
    const page = new HomePage()
    start(page)
    await wait(90)
    assert.deepEqual(shownIn(page, 'resume'), ['a', 'b'])
    page.ask(page.rows.resume.items[0], 'resume')
    choose('Remove from Continue watching')
    assert.equal(app.pages.length, 1)
    assert.deepEqual(shownIn(page, 'resume'), ['b'])
    await wait(120)
    assert.deepEqual(shownIn(page, 'resume'), ['b'])
    assert.deepEqual(kept.resume.map((x) => x.Id), ['b'])
    if (version === '12.1.0') assert.deepEqual(kept.sent.map((x) => [x[0], x[1].split('?')[0], x[2]]), [['POST', '/UserItems/a/UserData', { PlaybackPositionTicks: 0 }]])
    else assert.deepEqual(kept.sent.map((x) => x.slice(0, 2)), [['DELETE', '/Users/12345678/PlayingItems/a?positionTicks=0'], ['DELETE', '/Users/12345678/PlayingItems/a2?positionTicks=0']])
    // Watching some of it again brings it back.
    kept.resume = [film('a', 'Dune'), film('b')]
    changed()
    await page.load()
    assert.deepEqual(shownIn(page, 'resume'), ['a', 'b'])
    page.hidden()
  })
}

test('what the server wouldn\u2019t take out of a row is back in it', async () => {
  const kept = server({ resume: [episode('e1', 1), film('b')], refuses: true }), page = new HomePage()
  start(page)
  await wait(90)
  page.ask(page.rows.resume.items[0], 'resume')
  choose('Remove from Continue watching')
  assert.deepEqual(shownIn(page, 'resume'), ['b'])
  await wait(40)
  assert.deepEqual(shownIn(page, 'resume'), ['e1', 'b'])
  assert.equal(remembered.isHidden(episode('e1', 1)), false)
  assert.deepEqual(kept.memory.hidden, [])
  page.hidden()
})

test('an episode taken out doesn\u2019t move to Next up, and is back once its show is watched', async () => {
  const kept = server({ resume: [episode('e1', 1)], next: [episode('x9', 9)] }), page = new HomePage()
  start(page)
  await wait(90)
  page.ask(page.rows.resume.items[0], 'resume')
  kept.next = [episode('e1', 1), episode('x9', 9)]
  choose('Remove from Continue watching')
  await wait(120)
  assert.deepEqual(shownIn(page, 'resume'), [])
  assert.deepEqual(shownIn(page, 'next'), ['x9'])
  page.ask(page.rows.next.items[0], 'next')
  choose('Remove from Next up')
  assert.deepEqual(shownIn(page, 'next'), [])
  await wait(40)
  assert.deepEqual(kept.memory.hidden.map((x) => x.item), ['x9', 'e1'])
  // Nothing about the episode itself changes.
  assert.equal(kept.sent.length, 1)
  remembered.unhide(episode('e2', 2))
  await wait(40)
  assert.deepEqual(kept.memory.hidden, [])
  changed()
  await page.load()
  assert.deepEqual(shownIn(page, 'next'), ['e1', 'x9'])
  page.hidden()
})

test('recent searches go on top of what another device left, newest first and once each', async () => {
  const kept = server()
  await remembered.refresh()
  kept.memory = { recent: [{ words: 'from the phone' }], hidden: [{ item: 'h', show: 's' }] }
  remembered.searched('dune')
  remembered.searched('Alien')
  remembered.searched('Dune')
  await wait(40)
  assert.deepEqual(kept.memory.recent.map((x) => x.words), ['Dune', 'Alien', 'from the phone'])
  assert.deepEqual(kept.memory.hidden, [{ item: 'h', show: 's' }])
  // What was opened stands in for the words that led to it.
  remembered.opened(film('a', 'Dune: Part Two'), 'dune')
  await wait(40)
  assert.deepEqual(remembered.memory().recent.map(remembered.idOf), ['a', 'words/alien', 'words/from the phone'])
  for (let i = 0; i < 20; i++) remembered.searched(`words ${i}`)
  await wait(60)
  assert.equal(kept.memory.recent.length, 12)
  remembered.forget('words/words 19')
  assert.equal(remembered.memory().recent[0].words, 'words 18')
  remembered.forgetAll()
  await wait(60)
  assert.deepEqual(kept.memory.recent, [])
  assert.equal(kept.memory.hidden.length, 1)
})

test('suggestions are asked for without everything the server knows, and stay whatever it does', async () => {
  for (const version of ['10.8.13', '10.10.7', '12.4.0']) {
    const asked = []
    server({ version, more: { '/Items?': (path) => { asked.push(path); return { Items: movies(3) } } } })
    assert.equal((await app.client.suggestions()).length, 3)
    assert.equal(asked.length, 1)
    // The choice is the one the server's own address for suggestions makes.
    const query = Object.fromEntries(new URLSearchParams(asked[0].split('?')[1])), { userId, includeItemTypes, recursive, sortBy, limit, excludeLocationTypes, collapseBoxSetItems } = query
    assert.deepEqual({ userId, includeItemTypes, recursive, sortBy, limit, excludeLocationTypes, collapseBoxSetItems }, { userId: account.user, includeItemTypes: 'Movie,Series', recursive: 'true', sortBy: 'Random', limit: '24', excludeLocationTypes: 'Virtual', collapseBoxSetItems: 'false' })
    assert.equal(query.fields, 'PrimaryImageAspectRatio')
  }
  let many = 0
  server({ more: { '/Items?': () => { if (!many) throw new Error('gone'); return { Items: movies(many) } } } })
  const opened = () => { const page = new SearchPage(); page.input.el.focus = () => {}; page.input.el.blur = () => {}; start(page); return page }
  // Nothing comes the first time, and then they're there as soon as the server is.
  assert.deepEqual(shownIn(opened(), 'Suggested'), [])
  await wait(80)
  assert.deepEqual(shownIn(app.pages[0], 'Suggested'), [])
  many = 2
  const page = opened()
  await wait(80)
  const ranked = shownIn(page, 'Suggested')
  assert.deepEqual(ranked.slice().sort(), ['m0', 'm1'])
  // An hour later the server doesn't answer, and what was there still is.
  many = 0
  changed()
  const later = opened()
  assert.deepEqual(shownIn(later, 'Suggested'), ranked)
  await wait(120)
  assert.deepEqual(shownIn(later, 'Suggested'), ranked)
  start(new Page())
  useAccount(null)
})

test('search opens on what was looked for before, and only brings the keyboard when there\u2019s nothing', async () => {
  let many = 3
  const kept = server({ more: { '/Items?': (path) => ({ Items: /ids=/.test(path) ? [film('a', 'Dune')] : /sortBy=Random/.test(path) ? movies(many) : [] }) } })
  let typed = 0
  const opened = () => { const page = new SearchPage(); page.input.el.focus = () => { typed++ }; page.input.el.blur = () => {}; start(page); return page }
  opened()
  assert.equal(typed, 1)
  await wait(60)
  kept.memory = { recent: [{ words: 'alien' }, { item: 'a', type: 'Movie', name: 'Dune' }, { item: 'song', type: 'Audio', name: 'A song' }], hidden: [] }
  await remembered.refresh()
  many = 5
  changed()
  const page = opened()
  assert.equal(typed, 1)
  assert.deepEqual(shownIn(page, 'Recent'), ['a', 'song'])
  assert.equal(page.wordLine.list.length, 1)
  await wait(120)
  assert.equal(page.rows.Recent.items[0].ProductionYear, 2020)
  assert.deepEqual(shownIn(page, 'Suggested'), ['m0', 'm1', 'm2'])
  // Other suggestions wait for the next time.
  assert.equal(JSON.parse(localStorage.getItem(`page suggestions ${account.user}`)).length, 5)
  page.key('ok')
  assert.equal(typed, 2)
  page.ask(page.rows.Recent.items[0])
  choose('Remove from Recent')
  assert.deepEqual(shownIn(page, 'Recent'), ['song'])
  await wait(40)
  assert.deepEqual(kept.memory.recent.map(remembered.idOf), ['words/alien', 'song'])
  page.focus(page.wordLine)
  page.key('hold')
  choose('Remove from Recent')
  assert.equal(page.wordLine, null)
  assert.equal(page.line, page.input)
})

test('what\u2019s been watched is still in recently added', async () => {
  const asked = []
  server({ more: { '/Items?': (path) => { asked.push(path); return { Items: movies(3, [0]) } }, '/Items/Latest': (path) => [/isPlayed=true/.test(path) ? Object.assign(film('new'), { DateCreated: '2026-02-01' }) : Object.assign(film('old'), { DateCreated: '2026-01-01' })] } })
  assert.deepEqual((await app.client.latest({ Id: 'l', CollectionType: 'movies' })).map((x) => x.Id), ['m0', 'm1', 'm2'])
  assert.ok(!/isPlayed|IsUnplayed/.test(asked[0]) && /sortBy=DateCreated/.test(asked[0]))
  await app.client.latest({ Id: 'l', CollectionType: 'tvshows' })
  assert.match(asked[1], /sortBy=DateLastContentAdded/)
  assert.deepEqual((await app.client.latest({ Id: 'l', CollectionType: 'homevideos' })).map((x) => x.Id), ['new', 'old'])
})

test('OK on Continue watching or Next up opens that exact title, with a separate Play shortcut', async () => {
  const a = film('title-a'), b = episode('title-b', 2)
  server({ resume: [a], next: [b], more: { '/Items/title-a?': () => a, '/Items/title-b?': () => b } })
  const home = new HomePage()
  start(home)
  await wait(100)
  for (const [row, item] of [[home.rows.resume, a], [home.rows.next, b]]) {
    assert.equal(typeof row.play, 'function')
    home.focus(row)
    home.key('ok')
    const title = app.pages.at(-1)
    assert.ok(title instanceof TitlePage)
    assert.equal(title.item.Id, item.Id)
    assert.equal(app.player, null)
    assert.equal(title.actions.list[0].key, 'play')
    assert.ok(title.actions.list.some((x) => x.key === 'Details'))
    if (item === b) assert.ok(title.actions.list.some((x) => x.key === 'Go to show'))
    close()
  }
  start(new Page())
  useAccount(null)
})

test('filters combine, reverse the sort and stay scoped to this account and library', async () => {
  server({ more: { '/Items/Filters': () => ({ Years: [2021, 2024], Tags: ['A', 'B'], OfficialRatings: ['PG'] }) } })
  const library = { Id: 'narrow', Name: 'Movies', CollectionType: 'movies' }
  const page = new LibraryPage(library)
  start(page)
  await page.filters()
  choose('Year')
  choose('2024')
  await page.filters()
  choose('4K')
  page.pick({ sort: 0, descending: true, keep: 4 })
  assert.equal(page.query.years, '2024')
  assert.equal(page.query.is4K, true)
  assert.equal(page.query.filters, 'IsResumable')
  assert.equal(page.query.sortOrder, 'Descending')
  assert.deepEqual(new LibraryPage(library).query, page.query)
  assert.equal(new LibraryPage({ ...library, Id: 'other' }).query.years, undefined)
  await page.filters()
  choose('Clear filters')
  assert.equal(page.query.is4K, undefined)
  assert.equal(page.query.filters, undefined)
  start(new Page())
  useAccount({ ...account, user: 'other' })
  assert.equal(new LibraryPage(library).query.sortOrder, undefined)
  useAccount(null)
})

test('prebuilt library grids, paging and bar previews share the restored query even when refresh fails', async () => {
  const films = { Id: 'saved-films', Name: 'Films', CollectionType: 'movies' }
  const music = { Id: 'saved-music', Name: 'Music', CollectionType: 'music' }
  useAccount(account)
  start(new Page())
  app.libraries = [films, music]
  write('library options ' + account.user + '/' + films.Id, { sort: 1, keep: 3, filters: { years: [2025] } })
  write('library options ' + account.user + '/' + music.Id, { type: 'MusicArtist' })
  const calls = []
  app.client.items = async (query) => {
    calls.push(query)
    if (query.includeItemTypes === 'MusicArtist') return { Items: [{ Id: 'artist', Type: 'MusicArtist', Name: 'Artist' }], TotalRecordCount: 1 }
    if (query.filters === 'IsFavorite' && query.years === '2025' && query.sortBy === 'DateCreated,SortName' && query.sortOrder === 'Descending') {
      return { Items: movies(query.startIndex ? 1 : 100), TotalRecordCount: 101 }
    }
    return { Items: movies(2), TotalRecordCount: 2 }
  }
  const home = new HomePage()
  home.bar.list[2].focused()
  await buildLibraries()
  assert.equal(calls.length, 2)
  home.bar.list[1].run()
  const page = app.pages.at(-1)
  assert.equal(page.grid.count, 101)
  page.grid.need(100)
  await wait(1)
  assert.deepEqual(calls[2], { ...calls[1], startIndex: 100 })
  changed()
  app.client.items = async () => { throw Error('offline') }
  page.bar.list[2].run()
  await wait(1)
  const artists = app.pages.at(-1)
  assert.equal(artists.query.includeItemTypes, 'MusicArtist')
  assert.deepEqual(artists.grid.items.map((x) => x.Id), ['artist'])
  home.bar.release()
  start(new Page())
  useAccount(null)
})

test('an old first page cannot seed a library after its options change during prefetch', async () => {
  const library = { Id: 'racing', Name: 'Saved', CollectionType: 'movies' }
  useAccount(account)
  start(new Page())
  app.libraries = [library]
  let finish
  app.client.items = () => new Promise((resolve) => { finish = resolve })
  const building = buildLibraries()
  write('library options ' + account.user + '/' + library.Id, { keep: 3 })
  finish({ Items: movies(3), TotalRecordCount: 3 })
  await building
  const home = new HomePage()
  home.bar.list[1].run()
  const page = app.pages.at(-1)
  assert.equal(page.query.filters, 'IsFavorite')
  assert.ok(!page.grid)
  finish({ Items: movies(1), TotalRecordCount: 1 })
  await wait(1)
  assert.equal(page.grid.count, 1)
  home.bar.release()
  start(new Page())
  useAccount(null)
})
