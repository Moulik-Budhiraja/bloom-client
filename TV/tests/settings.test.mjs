// The settings, gone through with the remote, and what they do to the pages.
import test from 'node:test'
import assert from 'node:assert/strict'
import { wait } from './setup.mjs'
const { app, start, top, useAccount } = await import('../src/app.js')
const { isLocal, prefs, refreshPreferences, setLocal, setPref, usual } = await import('../src/preferences.js')
const { HomePage, LibraryPage } = await import('../src/pages.js')
const { SettingsPage } = await import('../src/settings.js')
const { TitlePage } = await import('../src/title.js')
const { cardSize, Grid, Page, Row } = await import('../src/ui.js')
const { accountKey, forgetPages, remove, write } = await import('../src/store.js')

const LIBRARIES = [{ Id: 'films', Name: 'Films', CollectionType: 'movies' }, { Id: 'shows', Name: 'Shows', CollectionType: 'tvshows' }, { Id: 'tv', Name: 'Live', CollectionType: 'livetv' }, { Id: 'songs', Name: 'Songs', CollectionType: 'music' }]
const ImageTags = { Primary: 'p' }
const film = (Id) => ({ Id, Name: Id, Type: 'Movie', ImageTags }), episode = (Id, n, more) => ({ Id, Name: Id, Type: 'Episode', ImageTags, SeriesId: 'show', SeriesName: 'Show', SeasonId: 's1', ParentIndexNumber: 1, IndexNumber: n, ...more })
let users = 0
/** A server for an account of its own, with everything it was asked. */
async function begin(t, { settings = {}, configuration = {}, answers = {} } = {}) {
  const account = { base: 'http://server', server: 'one', user: `settings${++users}`, token: 't', version: '12.1.0', userName: 'Someone' }
  const it = { settings, configuration, asked: [], sent: [], account }
  const routes = [
    [/bloomsettings/, () => ({ CustomPrefs: { bloom: JSON.stringify(it.settings) } })], [/Users\/Me/, () => ({ Configuration: it.configuration })], [/UserViews/, () => ({ Items: LIBRARIES })],
    [/Endpoint/, () => ({ IsInNetwork: true })],
  ]
  globalThis.fetch = async (url, { method = 'GET', body } = {}) => {
    const path = url.replace(account.base, '')
    if (method !== 'GET') {
      it.sent.push({ method, path, body: body && JSON.parse(body) })
      const refusal = Object.keys(answers).find((x) => path.startsWith(x))
      if (refusal && answers[refusal](path, JSON.parse(body || 'null')) === false) return { ok: false, status: 403, text: async () => '' }
      if (/bloomsettings/.test(path)) it.settings = JSON.parse(JSON.parse(body).CustomPrefs.bloom)
      if (/Users\/Configuration/.test(path)) it.configuration = JSON.parse(body)
      return { ok: true, text: async () => '' }
    }
    it.asked.push(path)
    const own = Object.keys(answers).find((x) => path.startsWith(x)), known = own ? answers[own] : (routes.find((x) => x[0].test(path)) || [0, () => ({ Items: [], TotalRecordCount: 0 })])[1]
    return { ok: true, text: async () => JSON.stringify(known(path)), arrayBuffer: async () => new ArrayBuffer(1000) }
  }
  forgetPages()
  for (const page of ['views', 'home']) remove(`page ${page} ${accountKey(account)}`)
  write(`page views ${accountKey(account)}`, LIBRARIES)
  useAccount(account)
  await refreshPreferences()
  t.after(async () => {
    start(new Page())
    useAccount(null)
    // The mock replies immediately. Let the remaining writes finish before the next test replaces fetch.
    await new Promise(setImmediate)
  })
  return it
}
const until = async (is, what) => { for (let i = 0; i < 400 && !is(); i++) await wait(5); assert.ok(is(), what) }
const words = (el) => (el.words || '') + el.children.map(words).join('')
const label = (page) => words(page.line.el.children[0]), at = (page) => page.line.list[page.line.at], now = (page) => words(at(page).el)
const chosen = (page) => page.line.list.filter((x) => x.el.classList.contains('on') && x !== page.line.apart).map((x) => words(x.el)).join()
const press = (page, ...keys) => keys.forEach((x) => page.key(x))
/** Goes to a tab, and down to a line by its name. */
function go(page, tab, name) {
  if (page.line !== page.tabs) page.back()
  for (let i = 0; i < 6; i++) press(page, 'left')
  while (now(page) !== tab) { const before = now(page); press(page, 'right'); assert.notEqual(now(page), before, `no tab ${tab}`) }
  for (let i = 0; name && label(page) !== name; i++) { assert.ok(i < 30, `no line ${name}`); press(page, 'down') }
}
/** Moves along the line to a word or a symbol and presses it. */
function choose(page, name) {
  const to = page.line.list.findIndex((x) => x.name === name || words(x.el) === name)
  assert.ok(to >= 0, `${label(page)} has no ${name}`)
  while (page.line.at !== to) press(page, page.line.at < to ? 'right' : 'left')
  press(page, 'ok')
}
const open = () => start(new SettingsPage()) || top()

test('the remote gets to every setting, and everything a line offers does what it says', async (t) => {
  await begin(t)
  t.mock.timers.enable({ apis: ['Date'], now: new Date(2027, 0, 1).getTime() })
  const page = open(), seen = {}
  assert.equal(page.line, page.tabs)
  for (const tab of ['Playback', 'Sound', 'Subtitles', 'Look', 'Home', 'Account']) {
    assert.equal(now(page), tab)
    const names = []
    for (press(page, 'down'); ; press(page, 'down')) {
      const { line } = page, key = line.key_
      names.push(label(page))
      if (key && key !== 'homeSections' && !line.el.classList.contains('steps')) {
        // Every choice can be reached and makes the setting something else.
        const values = new Set()
        press(page, ...Array(25).fill('left'))
        for (let i = 0; ; i++) {
          press(page, 'ok')
          assert.equal(chosen(page), now(page), `${label(page)}: ${now(page)}`)
          values.add(JSON.stringify(prefs[key]))
          const was = page.line.at
          press(page, 'right')
          if (page.line.isApart) break
          assert.notEqual(page.line.at, was)
        }
        assert.equal(values.size, line.list.length - 1, label(page))
      }
      const before = page.at
      page.focus(line)
      press(page, 'down')
      if (page.at === before) break
      press(page, 'up')
    }
    seen[tab] = names
    page.back()
    press(page, 'right')
  }
  assert.deepEqual(seen, {
    Playback: ['At home', 'Away from home', 'Largest picture', 'Connection', 'HDR', 'Play the next episode', 'Ask if you’re still watching', 'Skip back', 'Skip forward', 'Rewind when resuming', 'Remember the speed', 'Show time left', 'Hide the controls after', 'Trailers before movies', 'Intros', 'Recaps', 'Credits', 'Previews', 'Ads'],
    Sound: ['Channels', 'Preferred audio', 'Use the file’s own default', 'Remember what you pick', 'Quality', 'Theme music on show pages'],
    Subtitles: ['Subtitles', 'Preferred language', 'Remember what you pick', 'Size', 'Height', 'Font', 'Color', 'Bold', 'Outline', 'Text strength', 'Background', 'Burn in when converting'],
    Look: ['Posters', 'Text', 'Names underneath', 'Mark what’s watched', 'Titles'],
    Home: ['Continue watching and next up', 'Recording now', 'Recently added', 'Continue listening', 'On now', 'Forget shows after', 'Include shows you’re rewatching', 'Films', 'Shows', 'Live', 'Songs', 'Show missing episodes'],
    Account: ['Other addresses', 'Accounts', 'Passcode', 'Password', 'Quick Connect', 'Requests', '', 'Saved artwork'],
  })
})

test('December adds Wrapped without moving focus, even with Account already open', async (t) => {
  await begin(t)
  t.mock.timers.enable({ apis: ['Date', 'setTimeout'], now: new Date(2027, 10, 30, 23, 59, 59).getTime() })
  const page = open()
  go(page, 'Account', 'Passcode')
  press(page, 'down')
  assert.equal(label(page), 'Password')
  t.mock.timers.tick(1000)
  assert.equal(label(page), 'Password')
  press(page, 'up')
  assert.equal(label(page), 'Wrapped')
  assert.ok(!page.line.el.classList.contains('gone'))
})

test('at New Year the TV drops Wrapped, including a press still loading the show', async (t) => {
  await begin(t)
  t.mock.timers.enable({ apis: ['Date', 'setTimeout'], now: new Date(2027, 11, 31, 23, 59, 59).getTime() })
  const page = open()
  go(page, 'Account', 'Wrapped')
  const { line } = page, opening = at(page).run()
  t.mock.timers.tick(1000)
  await opening
  assert.equal(top(), page)
  assert.equal(page.line, page.tabs)
  assert.ok(line.el.classList.contains('gone'))
  assert.ok(!page.lines.includes(line))
  go(page, 'Account', 'Passcode')
  press(page, 'down')
  assert.equal(label(page), 'Password')
})

test('a setting can be kept on this TV and given back, and Down goes along the ends of the lines', async (t) => {
  const it = await begin(t, { settings: { skipBack: { value: '15', updated: 1 }, homeBitrate: { value: '6000000', updated: 1 } } }), page = open()
  go(page, 'Playback', 'At home')
  assert.equal(chosen(page), '6 Mbps')
  go(page, 'Playback', 'Skip back')
  assert.equal(now(page), '15 s')
  const scope = () => page.line.list[page.line.list.length - 1].el
  assert.equal(words(scope()), 'All devices')
  press(page, 'right', 'right', 'ok')
  assert.equal(words(scope()), 'This TV')
  assert.ok(scope().classList.contains('f'))
  press(page, 'left', 'ok')
  assert.deepEqual([prefs.skipBack, isLocal('skipBack')], [30, true])
  it.settings.skipBack = { value: '5', updated: 2 }
  await refreshPreferences()
  assert.equal(prefs.skipBack, 30)
  press(page, 'right', 'down', 'ok')
  assert.deepEqual([label(page), isLocal('skipForward')], ['Skip forward', true])
  // The line without one of its own is no obstacle.
  for (let i = 0; label(page) !== 'Largest picture'; i++) { assert.ok(i < 10); press(page, 'up') }
  assert.equal(now(page), 'All devices')
  go(page, 'Playback', 'Skip back')
  press(page, 'right', 'ok')
  await refreshPreferences()
  assert.deepEqual([prefs.skipBack, chosen(page), words(scope()), scope().classList.contains('f')], [5, '5 s', 'All devices', true])
  assert.deepEqual(it.sent, [])
})

test('shares go up and down in steps, stop at their ends and can be put back', async (t) => {
  await begin(t)
  const page = open()
  go(page, 'Subtitles', 'Size')
  const value = () => words(page.line.strip.children[1])
  assert.deepEqual([value(), page.line.list.length], ['100%', 3])
  choose(page, 'plus')
  press(page, 'ok')
  assert.deepEqual([value(), prefs.subtitleSize, at(page).name], ['120%', 120, 'plus'])
  assert.match(page.sample.style.cssText, /font-size:41\.98px/)
  press(page, 'right', 'ok')
  // With nothing left to put back, focus goes to what's next to it.
  assert.deepEqual([value(), at(page).name, page.line.list.length], ['100%', 'plus', 3])
  go(page, 'Subtitles', 'Height')
  choose(page, 'minus')
  assert.deepEqual([value(), at(page).el.classList.contains('dim')], ['0%', true])
  for (let i = 0; i < 30; i++) choose(page, 'plus')
  assert.equal(value(), '60%')
})

test('the rows of the home page are put in order and turned off, including continue listening', async (t) => {
  await begin(t)
  const page = open(), order = () => page.lines.filter((x) => x.section).map((x) => x.section)
  go(page, 'Home', 'Recently added')
  choose(page, 'up')
  assert.deepEqual(order(), ['continueWatching', 'latest', 'recordings', 'resumeAudio', 'liveTV'])
  assert.deepEqual([label(page), at(page).name], ['Recently added', 'up'])
  press(page, 'ok')
  // It can't go any further, so the other arrow has focus.
  assert.deepEqual([order()[0], label(page), at(page).name], ['latest', 'Recently added', 'down'])
  assert.deepEqual(prefs.homeSections, ['latest', 'continueWatching', 'recordings', 'resumeAudio', 'liveTV'])
  go(page, 'Home', 'Continue watching and next up')
  choose(page, 'Off')
  assert.deepEqual(prefs.homeSections, ['latest', 'recordings', 'resumeAudio', 'liveTV'])
  assert.deepEqual([label(page), order()], ['Continue watching and next up', ['latest', 'recordings', 'resumeAudio', 'liveTV', 'continueWatching']])
  assert.deepEqual(page.line.list.map((x) => words(x.el)), ['On', 'Off', 'All devices'])
  choose(page, 'On')
  assert.deepEqual(prefs.homeSections, ['latest', 'recordings', 'resumeAudio', 'liveTV', 'continueWatching'])
})

test('how loud theme music is only matters while there’s some', async (t) => {
  await begin(t)
  const page = open(), names = () => page.lines.slice(1).map((x) => words(x.el.children[0]))
  go(page, 'Sound', 'Theme music on show pages')
  assert.equal(names().includes('Theme volume'), false)
  choose(page, 'On')
  press(page, 'down')
  assert.equal(label(page), 'Theme volume')
  choose(page, 'Loud')
  assert.equal(prefs.backdropMusicVolume, 75)
  // Another device can turn it off meanwhile.
  setPref('showBackdropMusic', false)
  assert.equal(page.line, page.tabs)
})

test('the account: another device is let in, and the password changes only when both are the same', async (t) => {
  let isWrong = true
  const it = await begin(t, { answers: { '/QuickConnect/Authorize': () => !isWrong, '/Users/Password': () => !isWrong } }), page = open(), said = () => (page.said ? words(page.said) : '')
  const type = (value) => { top().input.el.value = value; top().input.done() }
  go(page, 'Account', 'Quick Connect')
  press(page, 'ok')
  type('')
  assert.notEqual(top(), page, 'nothing was typed yet')
  type('123 456')
  await until(() => said() === 'That code didn’t work.')
  isWrong = false
  press(page, 'ok')
  type('123 456')
  await until(() => said() === 'The other device is signed in')
  assert.match(it.sent.at(-1).path, /code=123456/)
  press(page, 'up')
  assert.equal(label(page), 'Password')
  press(page, 'ok')
  // There may be none yet.
  type(''); type('new'); type('newer')
  assert.equal(said(), 'Those weren’t the same, so your password hasn’t changed.')
  assert.equal(it.sent.length, 2)
  press(page, 'ok')
  type('old'); type('new'); type('new')
  await until(() => /Password changed/.test(said()))
  assert.deepEqual(it.sent.at(-1).body, { CurrentPw: 'old', NewPw: 'new' })
  isWrong = true
  press(page, 'ok')
  type('older'); type('new'); type('new')
  await until(() => said() === 'Your current password wasn’t right.')
  assert.equal(top(), page)
})

test('the connection is measured and can be measured again', async (t) => {
  await begin(t)
  const page = open()
  go(page, 'Playback', 'Connection')
  assert.equal(now(page), 'Test the speed')
  press(page, 'ok')
  assert.equal(now(page), 'Testing…')
  await until(() => /Mbps, test again/.test(now(page)))
  app.client.measureSpeed = async () => { throw Error('offline') }
  press(page, 'ok')
  await until(() => page.said)
  assert.equal(words(page.said), 'The server didn’t answer the test.')
})

// What they do to the pages

test('the home page has the rows that are on, in their order, and only the libraries that are shown', async (t) => {
  const it = await begin(t, { answers: {
    '/UserItems/Resume': (path) => ({ Items: /mediaTypes=Audio/.test(path) ? [{ Id: 'music', Type: 'Audio', Name: 'Music' }] : [film('half')] }), '/Shows/NextUp': () => ({ Items: [episode('next', 2)] }), '/LiveTv/Channels': () => ({ Items: [{ Id: 'one', Name: 'One', Type: 'TvChannel', ImageTags }] }),
    '/LiveTv/Recordings': () => ({ Items: [{ Id: 'taped', Name: 'Taped', Type: 'Recording', ImageTags }] }), '/Items?': (path) => ({ Items: /parentId=songs/.test(path) ? [] : /parentId=films/.test(path) ? [film('new')] : [{ ...film('series'), Type: 'Series' }] }),
  } })
  const home = new HomePage(), rows = () => home.lines.slice(1).map((x) => Object.keys(home.rows).find((y) => home.rows[y] === x)), bar = () => home.bar.list.map((x) => words(x.el)).filter(Boolean)
  start(home)
  await until(() => rows().length === 7, 'all of the rows')
  assert.deepEqual(rows(), ['resume', 'next', 'recordings', 'films', 'shows', 'audio', 'live'])
  assert.deepEqual(bar(), ['Home', 'Films', 'Shows', 'Live', 'Songs', 'Explore', 'Downloads', 'SyncPlay', 'S'])
  assert.match(it.asked.find((x) => /NextUp/.test(x)), /nextUpDateCutoff=/)
  assert.doesNotMatch(it.asked.find((x) => /NextUp/.test(x)), /enableRewatching/)
  const { line } = home
  setPref('homeSections', ['latest', 'liveTV', 'continueWatching'])
  assert.deepEqual(rows(), ['films', 'shows', 'live', 'resume', 'next'])
  assert.equal(home.line, line)
  setPref('hiddenLibraries.films', true)
  setPref('hiddenLibraries.tv', true)
  assert.deepEqual([rows(), bar()], [['shows', 'resume', 'next'], ['Home', 'Shows', 'Songs', 'Explore', 'Downloads', 'SyncPlay', 'S']])
  it.asked.length = 0
  setPref('nextUpRewatching', true)
  setPref('nextUpDays', 30)
  setPref('homeSections', ['continueWatching'])
  await until(() => it.asked.some((x) => /NextUp/.test(x)), 'asked again')
  await wait(50)
  assert.match(it.asked.find((x) => /NextUp/.test(x)), /enableRewatching=true/)
  const cutoff = /nextUpDateCutoff=([^&]*)/.exec(it.asked.find((x) => /NextUp/.test(x)))[1]
  assert.ok(Math.abs(Date.now() - 30 * 86400000 - new Date(decodeURIComponent(cutoff)).getTime()) < 60000)
  // Nothing is asked about rows that are off.
  assert.equal(it.asked.some((x) => /LiveTv|parentId/.test(x)), false)
  setPref('hiddenLibraries.films', false)
  setPref('homeSections', usual.homeSections)
  await until(() => rows().length === 5, 'what was hidden')
  assert.deepEqual(rows(), ['resume', 'next', 'films', 'shows', 'audio'])
})

test('the page a library was opened from has the new bar too, with focus where it was', async (t) => {
  await begin(t, { answers: { '/Items?': () => ({ Items: [film('a')], TotalRecordCount: 1 }) } })
  const page = new LibraryPage(LIBRARIES[0])
  start(page)
  await until(() => page.grid)
  page.focus(page.bar)
  while (page.bar.at < page.bar.list.length - 1) page.key('right')
  setPref('hiddenLibraries.shows', true)
  assert.deepEqual(page.bar.list.map((x) => words(x.el)).filter(Boolean), ['Home', 'Films', 'Live', 'Songs', 'Explore', 'Downloads', 'SyncPlay', 'S'])
  assert.deepEqual([page.line, page.bar.at, page.lines.filter((x) => x.isBar).length], [page.bar, page.bar.list.length - 1, 1])
})

test('posters come in any size, and names and marks can go', async (t) => {
  await begin(t)
  const items = Array.from({ length: 20 }, (_, i) => ({ Id: String(i) })), options = { shape: 'poster', draw: (item) => ({ title: item.Id, picture: null, isPlayed: true }) }
  // As many as before at the sizes there used to be.
  assert.deepEqual([80, 100, 120].map((x) => cardSize('poster', x, true).columns), [7, 6, 5])
  assert.deepEqual([80, 100, 120].map((x) => cardSize('poster', x, true).width), [211, 254, 313])
  for (const isGrid of [false, true]) {
    const page = new Page(), line = isGrid ? new Grid(options) : new Row({ ...options, items })
    page.add(line)
    line.set(items, items.length)
    line.at = 11
    start(page)
    for (const size of [120, 60, 180, 100]) {
      setPref('cardSize', size)
      assert.equal(line.at, 11)
      assert.ok(line.ring.isOn)
      assert.equal(line.cards.get(11).style.width, `${cardSize('poster', size, isGrid).width}px`)
    }
    const parts = () => { const card = line.cards.get(11); return [card.children.length, card.children[0].children.some((x) => x.className === 'seen'), card.style.height] }
    assert.deepEqual(parts(), [2, true, '469px'])
    setPref('textSize', 120)
    assert.deepEqual(parts(), [2, true, '483px'])
    setPref('textSize', 100)
    setPref('showsNames', false)
    setPref('showsWatchedMarks', false)
    assert.deepEqual(parts(), [1, false, '381px'])
    setPref('showsNames', true)
    setPref('showsWatchedMarks', true)
    start(new Page())
  }
  assert.equal(document.documentElement.style.fontSize, '10px')
})

test('a title has its logo or its name, and episodes that aren’t there are shown for those who ask', async (t) => {
  const show = { Id: 'show', Name: 'Show', Type: 'Series', ImageTags: { ...ImageTags, Logo: 'l' } }, there = episode('there', 1), gone = episode('gone', 2, { LocationType: 'Virtual' })
  const it = await begin(t, { answers: {
    '/Items/show?': () => show, '/Shows/show/Seasons': () => ({ Items: [{ Id: 's1', Name: 'Season 1', IndexNumber: 1 }] }), '/Shows/show/Episodes': (path) => ({ Items: /isMissing=false/.test(path) ? [there] : [there, gone] }), [`/Items?userId=settings${users + 1}&enableImageTypes=Primary%2CBackdrop%2CThumb%2CLogo&fields=Overview%2CPrimaryImageAspectRatio&parentId=s1`]: () => ({ Items: [there, gone, { ...gone, Id: 'before', IndexNumber: 0 }] }), '/Shows/NextUp': () => ({ Items: [there] }),
  } })
  const page = new TitlePage(show), name = () => words(page.name)
  start(page)
  await until(() => page.row && page.row.items.length, 'episodes')
  assert.deepEqual([name(), page.row.items.map((x) => x.Id)], ['', ['there']])
  setPref('showsLogos', false)
  assert.equal(name(), 'Show')
  setPref('DisplayMissingEpisodes', true)
  await until(() => page.row.items.length === 2, 'the missing one')
  page.focus(page.row)
  page.row.at = 1
  const card = page.row.cards.get(1)
  assert.ok(card.classList.contains('dim'))
  assert.match(words(card), /Not on the server/)
  // The server goes by the account, so where only this TV wants them it's asked in another way.
  setPref('DisplayMissingEpisodes', false)
  await until(() => page.row.items.length === 1, 'without it')
  setLocal('DisplayMissingEpisodes', true)
  setPref('DisplayMissingEpisodes', true)
  await until(() => page.row.items.length === 3, 'both of them')
  assert.deepEqual(page.row.items.map((x) => x.Id), ['before', 'there', 'gone'])
  it.sent.length = 0
  page.row.at = 2
  page.key('ok')
  page.key('hold')
  assert.equal(app.player, null)
  assert.equal(it.sent.some((x) => /Played/.test(x.path)), false)
})
