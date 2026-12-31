// The pages to browse: home, libraries, people, search and settings.
import { app, changed, close, gather, idle, load, open, prepare, retry, serverName, SHORT, signOut, start, startOver, swap, top, trouble } from './app.js'
import * as art from './art.js'
import { ServerError } from './api.js'
import { arrive } from './motion.js'
import { accountKey, read, write } from './store.js'
import { isHidden, prefs } from './preferences.js'
import * as text from './text.js'
import { Buttons, button, cardSize, Grid, h, icon, Menu, Page, Row } from './ui.js'
import * as remembered from './remembered.js'
import { chooseAccount, signInOrChoose } from './signin.js'
import { Groups, watchGroup } from './groups.js'
import { openElsewhere, watchDevices } from './devices.js'
import { playFolder } from './actions.js'
import { audioCard, listen, watchListening } from './listen.js'
import { openGuide } from './guide.js'
import { openDownloads, openExplore, searchSeerr, seerrCard, showSeerr } from './seerr.js'
import { tasteSuggestions } from './taste.js'
import { openOffline } from './offline.js'
import { view } from './viewer.js'
import { SettingsPage } from './settings.js'
import { credits, getReady, titleData, TitlePage } from './title.js'
import { drop, play, ready, still } from './player.js'

const WATCHABLE = ['movies', 'tvshows', 'homevideos', 'musicvideos', 'boxsets', 'livetv', 'playlists', 'folders', 'music', 'audiobooks', 'books', 'photos', 'homevideosandphotos', undefined, null, '']
export const watchable = () => app.libraries.filter((x) => WATCHABLE.includes(x.CollectionType))
const libraries = () => watchable().filter((x) => !isHidden(x))

// Cards

// The sizes the server makes. There are only a few, because it takes it a while to make the first of each.
const widthFor = (shape, widths) => { const width = Math.max(cardSize(shape).width, cardSize(shape, undefined, true).width); return widths.find((x) => x >= width) || widths[widths.length - 1] }
export const posterWidth = () => widthFor('poster', [268, 320, 410, 480])
export const wideWidth = () => widthFor('wide', [530, 620, 760, 920])
export const posterCard = (item) => ({ picture: art.poster(item, posterWidth()), title: text.name(item), line: text.line(item, true), progress: item.Type === 'Movie' ? text.progress(item) : 0, isPlayed: text.isPlayed(item) })
export const wideCard = (item) => ({ picture: art.wide(item, wideWidth()), title: text.name(item), line: text.line(item), progress: text.progress(item), isPlayed: text.isPlayed(item) })
export const watchCard = (item) => ({ picture: art.wide(item, wideWidth()), title: text.name(item), line: text.watchLine(item), progress: text.progress(item) })
const channelCard = (item) => ({ picture: art.poster(item, 320), title: item.Name, line: text.line(item) })

const MUSIC = ['Audio', 'AudioBook', 'MusicAlbum', 'MusicArtist', 'MusicGenre']
const SQUARE = MUSIC.concat('Photo', 'PhotoAlbum', 'TvChannel')
const WIDE_TYPES = ['Video', 'MusicVideo', 'Episode', 'Trailer', 'Recording', 'CollectionFolder', 'Folder', 'Playlist']
export const shapeOf = (item) => (SQUARE.includes(item.Type) ? 'square' : WIDE_TYPES.includes(item.Type) ? 'wide' : 'poster')
export const cardFor = (item) => (item.Seerr ? seerrCard : MUSIC.includes(item.Type) ? audioCard : item.Type === 'TvChannel' ? channelCard : shapeOf(item) === 'wide' ? wideCard : posterCard)

/** Opens whatever an item is. */
export function show(item) {
  if (item.Seerr) return showSeerr(item)
  if (MUSIC.includes(item.Type) || item.Type === 'Playlist') return listen(item)
  switch (item.Type) {
    case 'Photo': return view(item)
    case 'Episode': case 'Recording': case 'Book': case 'Movie': case 'Series': case 'Video': case 'MusicVideo': return open(new TitlePage(item))
    case 'Season': return open(new TitlePage(showOf(item), { season: item.Id }))
    case 'TvChannel': case 'Trailer': return play(item)
    case 'Genre': case 'Studio': {
      const key = item.Type === 'Genre' ? (item.Id ? 'genreIds' : 'genres') : (item.Id ? 'studioIds' : 'studios')
      return open(new ListPage(item.Name, { [key]: item.Id || item.Name, recursive: true, includeItemTypes: 'Movie,Series,MusicVideo,Video', sortBy: 'SortName' }))
    }
    case 'Person': return open(new ListPage(item.Name, { personIds: item.Id, recursive: true, includeItemTypes: 'Movie,Series', sortBy: 'PremiereDate,SortName', sortOrder: 'Descending' }))
    case 'BoxSet': return open(new ListPage(item.Name, { parentId: item.Id, sortBy: 'PremiereDate,ProductionYear,SortName' }))
    default: return open(new ListPage(item.Name, { parentId: item.Id, sortBy: 'IsFolder,SortName' }))
  }
}

/** What an episode or a season knows about its show, enough for the page to begin with. */
function showOf(item) {
  const show = { Id: item.SeriesId, Name: item.SeriesName, Type: 'Series', ImageTags: {}, ImageBlurHashes: item.ImageBlurHashes }
  if (item.SeriesPrimaryImageTag) show.ImageTags.Primary = item.SeriesPrimaryImageTag
  if (item.ParentLogoItemId === item.SeriesId && item.ParentLogoImageTag) show.ImageTags.Logo = item.ParentLogoImageTag
  if (item.ParentBackdropItemId === item.SeriesId) show.BackdropImageTags = item.ParentBackdropImageTags
  return show
}

// OK opens the page. A remote with a Play button can still start the selected file in one press.
function shortcut(line) {
  line.play = () => {
    const item = line.items[line.at]
    if (!item || item.LocationType === 'Virtual') return
    if (!item.Seerr && ['Movie', 'Episode', 'Recording', 'Video', 'MusicVideo'].includes(item.Type)) return play(item)
    if (!item.Seerr && ['Season', 'BoxSet'].includes(item.Type)) return playFolder(item, false)
    if (!item.Seerr && item.Type === 'Series') {
      const page = top(), client = app.client
      return load(`title ${item.Id}`, (early, old) => titleData(item, early, old), () => {}, { freshFor: 4000 })
        .then((data) => { if (page === top() && app.client === client && line.items[line.at] === item) data && data.upNext ? play(data.upNext) : show(item) },
          () => { if (page === top() && app.client === client) show(item) })
    }
    line.open(item)
  }
}

const PATIENCE = 3000
/** Runs `work` once no card waits for its picture: what it asks for would get ahead of them. One that never comes doesn't hold it up for good. Once a video plays there's no need for it anymore. */
function afterPictures(work) {
  const from = Date.now(), look = () => { if (app.player) return; if (art.isLoading() && Date.now() - from < PATIENCE) stop = idle(look, 50); else work() }
  let stop = idle(look, 0)
  return () => stop()
}

/** Gets ready for a title that has focus, once it's clear that it isn't just being passed. */
let cancelReady = () => {}
export function pointedAt(item, next) {
  cancelReady()
  if (!item || item.Seerr) return
  const isTitle = (one) => one && !one.Seerr && ['Movie', 'Series', 'Video'].includes(one.Type)
  const getData = async (one) => (isTitle(one) ? prepare(`title ${one.Id}`, (early, old) => titleData(one, early, old)) : null)
  const getPictures = (one, isFirst) => {
    if (!isTitle(one)) return
    if (prefs.showsLogos) art.prefetch(art.find(art.logo(one, 760), 500, isFirst))
    if (isFirst) art.prefetch(art.find(art.backdrop(one, 1920), 1920))
  }
  cancelReady = idle(() => {
    // Those of the cards go first anyway.
    getPictures(item, true)
    // OK may come any moment, so what it needs first doesn't wait.
    if (item.Type === 'Series') getData(item)
    if (['Movie', 'Episode', 'Video'].includes(item.Type)) getReady(item)
    cancelReady = afterPictures(() => {
      // The pictures under the first screen come once it's known what they are.
      getData(item).then((data) => { if (data && !app.player) prefetchDetails(data) })
      cancelReady = idle(() => { if (app.player) return; getData(next); getPictures(next) }, 500)
    })
  }, 180)
}
function prefetchDetails({ item, episodes, upNext }) {
  const at = Math.max(0, episodes.findIndex((x) => upNext && x.Id === upNext.Id)), people = credits(item.People || []).slice(0, 7)
  for (const x of people.reverse()) art.prefetch(art.find(art.poster(x, posterWidth()), posterWidth(), false))
  for (const x of episodes.slice(at, at + 4).reverse()) art.prefetch(art.find(art.wide(x, 530), 530, false))
}
/** In the rows where Play resumes right away, the video is opened too once focus stays on it. */
let cancelOpening = () => {}
function pointedAtPlayable(item, next) {
  pointedAt(item, next)
  cancelOpening()
  // Opening and letting go of a video both hold up the TV, so not for one that's only being passed.
  cancelOpening = idle(() => ready(item, true, true), 1800)
}

// The bar at the top

/** Keeps up with SyncPlay and the other devices. A library's bar can come back even after the page stopped showing. */
function watch(bar) {
  if (bar.release) return
  const stops = [watchGroup(bar), watchDevices(bar), watchListening(bar)]
  bar.release = () => { stops.forEach((stop) => stop()); bar.release = null }
}

function barFor(current) {
  const place = (name, key, make) => {
    const one = button(name, () => { if (current !== key) go(make) }, () => current === key)
    // The page behind the word is there by the time it's pressed.
    one.key = `library ${key}`
    one.focused = () => { if (key !== 'home') prepareLibrary(key) }
    return one
  }
  // Home always stays under the others, for Back to go to.
  const go = (make) => (current === 'home' ? open : swap)(make())
  const find = { key: 'search', el: h('div', 'button find', icon('search')), run: () => go(() => new SearchPage()) }
  const groups = app.sync && button('SyncPlay', () => open(new Groups()))
  if (groups) groups.key = 'group'
  const me = { key: 'settings', el: h('div', 'button me', (app.account.userName || '?').slice(0, 1).toUpperCase()), run: () => open(new SettingsPage()) }
  const elsewhere = { key: 'devices', el: h('div', 'button elsewhere', h('span', '')), run: openElsewhere }
  const whole = [
    { key: 'home', el: h('div', 'button', 'Home'), run: () => { if (current !== 'home') close() }, isOn: () => current === 'home' },
    ...libraries().map((x) => place(x.Name, x.Id, () => libraryPage(x))), { ...button('Explore', openExplore), key: 'explore' },
    { ...button('Downloads', openDownloads), key: 'downloads' }, find, elsewhere, groups, me,
  ].filter(Boolean), bar = new Buttons(whole.filter((x) => x !== elsewhere), 'bar')
  bar.isBar = true
  Object.assign(bar, { groups, elsewhere, whole })
  if (current === 'home' || current === 'search') watch(bar)
  bar.refresh()
  return bar
}
/** When the libraries change, keep the same library or action selected wherever it moved. */
function renewBar(page, key) {
  const { bar } = page, hadFocus = page.line === bar, selected = bar.list[bar.at]
  page.bar = page.add(barFor(key), bar)
  watch(page.bar)
  const at = page.bar.list.findIndex((x) => selected && x.key === selected.key)
  if (at >= 0) page.bar.at = at
  if (hadFocus) { page.at = page.lines.indexOf(page.bar); page.bar.focus() }
  else if (page.at < 0) page.focus(page.bar)
  page.drop(bar)
}
const isAboutLibraries = (keys) => keys.some((x) => x.startsWith('hiddenLibraries.'))

// Home

/** What was just taken out of a row, until the server's list goes without it. */
const withdrawn = () => app.client.withdrawn || (app.client.withdrawn = new Set())
const isWatched = (row) => row === 'resume' || row === 'next'
const isShown = (item, row) => app.client && !withdrawn().has(`${row} ${item.Id}`) && !(row === 'next' && remembered.isHidden(item))

export class HomePage extends Page {
  constructor() {
    super('home')
    this.rows = {}
    this.bar = this.add(barFor('home'))
  }
  shown(isNew) {
    // Back from a library goes Home. Back from a menu stays where that was opened.
    if (this.line === this.bar) {
      if (![this.bar.groups, this.bar.elsewhere].includes(this.bar.list[this.bar.at])) this.bar.at = 0
      this.bar.focus()
    }
    this.reveal(true)
    clearTimeout(this.soon)
    // On the way back the page moves first, and then hears what's new.
    if (isNew) this.load(); else this.soon = setTimeout(() => this.load(), 600)
    clearInterval(this.timer)
    this.timer = setInterval(() => this.load(), 300000)
  }
  hidden() { clearInterval(this.timer); clearTimeout(this.soon); cancelReady(); cancelOpening(); drop() }
  preferencesChanged(keys) {
    if (isAboutLibraries(keys)) renewBar(this, 'home')
    if (!isAboutLibraries(keys) && !keys.some((x) => ['homeSections', 'nextUpDays', 'nextUpRewatching'].includes(x))) return
    // A different set of rows gets its own attempts. Answers for the old choices are no longer useful.
    startOver(this)
    this.homeSettings = {}
    this.isLoading = false
    changed()
    if (this.data) this.show(this.data, true)
    // Someone who's going through the choices makes a few of these in a row.
    clearTimeout(this.soon)
    this.soon = setTimeout(() => this.load(true), 600)
  }
  back() { if (this.line === this.bar) return false; const first = this.lines.find((l) => l.isReady && !l.isBar); return this.line === first ? this.focus(this.bar) : this.focus(first) }

  /** `isStale` is for after something was changed: what's on its way then may be from before that. `again` asks only for what the server couldn't be reached for the last time, unless the rest is old by now too. */
  async load(isStale, again) {
    if (this.isLoading) { if (isStale || (this.isPart && !again)) this.isStale = true; return }
    const { client } = app, settings = this.homeSettings, current = () => client === app.client && settings === this.homeSettings && app.pages.includes(this)
    this.isLoading = true
    this.isStale = false
    if (!again || Date.now() - this.since > 300000) { this.came = new Set(); this.since = Date.now() }
    this.isPart = this.came.size > 0
    try {
      const names = () => JSON.stringify(app.libraries.map((x) => x.Id + x.Name))
      const views = load('views', () => app.client.views(), (list) => {
        const before = names()
        app.libraries = list
        if (names() !== before || !this.hasBar) this.newBar()
      }, { keeps: true, current })
      // On a first start they're worth a moment. After that what's being watched is asked for without them.
      if (!app.libraries.length) await Promise.race([views, new Promise((resolve) => setTimeout(resolve, 1000))])
      if (!current()) return
      const home = load('home', (early) => homeData(this.data, early, views, this.came, current), (data, isCopy) => this.show(data, isCopy), { keeps: true, merges: true, current })
      home.catch(() => {})
      await views
      const data = await home
      if (!current()) return
      this.prepareOthers()
      retry(this, data && data.isShort && SHORT, () => this.load(false, true))
    } catch (e) {
      if (!current()) return
      if (e instanceof ServerError && e.status === 401) { await signOut(); start(signInOrChoose()) }
      // With a copy of the page there's still something to look at.
      else if (!Object.keys(this.rows).length && app.pages.length === 1) {
        const page = trouble(e.status ? e.message : `${serverName()} isn’t answering`, [button('Try again', () => start(new HomePage())), window.indexedDB && button('Downloads', () => openOffline()), button('Change server', chooseAccount)])
        start(page)
        // Home needs the libraries and something to show, or it would only bring the message back.
        const look = async () => {
          try {
            const views = load('views', () => app.client.views(), (list) => { app.libraries = list }, { keeps: true })
            await views
            if (client !== app.client) return
            await load('home', (early) => homeData(null, early, views), () => {}, { keeps: true })
          } catch (x) { if (x.isAway) return retry(page, x, look) }
          if (top() === page) start(new HomePage())
        }
        retry(page, e, look)
        // When the TV wakes up.
        page.shown = look
      } else retry(this, e, () => this.load(false, true))
    }
    this.isLoading = false
    if (this.isStale && app.client && app.pages.includes(this)) return this.load()
  }
  newBar() {
    this.hasBar = true
    renewBar(this, 'home')
  }
  show(data, isCopy) {
    const wanted = [], shown = (row) => data[row].filter((x) => isShown(x, row))
    this.data = data
    if (!isCopy) for (const row of ['resume', 'next']) withdrawn().forEach((x) => { if (x.startsWith(`${row} `) && !data[row].some((y) => x === `${row} ${y.Id}`)) withdrawn().delete(x) })
    const add = (id, title, items, shape, draw, run) => { if (items.length) wanted.push([id, title, items, shape, draw, run]) }
    const isLiveHidden = app.libraries.some((x) => x.CollectionType === 'livetv' && isHidden(x)), shelves = (are) => data.shelves.filter((x) => are(x) && !(x.id === 'live' ? isLiveHidden : isHidden({ Id: x.id }))).forEach((x) => add(x.id, x.id === 'live' ? 'On now' : `Recently added in ${x.name}`, x.items, shapeOf(x.items[0]), cardFor(x.items[0]), show))
    const sections = {
      continueWatching: () => { add('resume', 'Continue watching', shown('resume'), 'wide', watchCard, show); add('next', 'Next up', shown('next'), 'still', watchCard, show) },
      resumeAudio: () => add('audio', 'Continue listening', data.audio || [], 'square', audioCard, listen),
      recordings: () => !isLiveHidden && add('recordings', 'Recording now', data.recordings || [], 'still', wideCard, show),
      latest: () => shelves((x) => x.id !== 'live'),
      liveTV: () => shelves((x) => x.id === 'live'),
    }
    for (const section of prefs.homeSections) if (sections[section]) sections[section]()
    for (const id of Object.keys(this.rows)) if (!wanted.some((w) => w[0] === id)) { const row = this.rows[id]; delete this.rows[id]; this.drop(row) }
    // Rows that come in another order now are put in their new places.
    const places = wanted.filter((w) => this.rows[w[0]]).map((w) => this.lines.indexOf(this.rows[w[0]]))
    if (places.some((x, i) => i && x < places[i - 1])) this.arrange(wanted.map((w) => this.rows[w[0]]).filter(Boolean))
    wanted.forEach(([id, title, items, shape, draw, run], i) => {
      if (this.rows[id]) return this.rows[id].set(items)
      const after = wanted.slice(i + 1).map((w) => this.rows[w[0]]).find(Boolean)
      this.rows[id] = this.add(new Row({ title, items, shape, draw, open: run, hold: isWatched(id) ? (item) => this.ask(item, id) : show, sleeps: true, focused: (item, next) => this.pointedAt(item, next, isWatched(id)) }), after)
      shortcut(this.rows[id])
      // A copy is there from the first moment, along with the page.
      if (!isCopy) arrive(this.rows[id].el)
    })
    if (wanted.length) { if (this.message) { this.message.remove(); this.message = null } }
    // Before the libraries are known nobody can say that.
    else if (this.hasBar && !this.message && prefs.homeSections.length) this.message = this.scroll.appendChild(h('h2', 'quiet', 'This server has nothing to watch yet.'))
    // The bar has focus only until there's something to watch, unless someone went there.
    if (!this.wasUsed && wanted.length) { this.wasUsed = true; this.focus(this.rows[wanted[0][0]]) } else this.wakeNear()
    this.reveal(true)
  }
  /** The settings can change what's here while they're over it, and then there's nothing to get ready for. */
  pointedAt(item, next, isPlayable) {
    if (top() !== this) return
    if (isPlayable) return pointedAtPlayable(item, next)
    cancelOpening()
    drop()
    pointedAt(item, next)
  }
  /** Puts the rows in this order, under the bar. The one with focus keeps it. */
  arrange(rows) {
    const { line } = this
    this.lines = this.lines.filter((x) => !rows.includes(x)).concat(rows)
    for (const row of rows) this.scroll.appendChild(row.el)
    if (this.message) this.scroll.appendChild(this.message)
    this.places.clear()
    this.at = this.lines.indexOf(line)
  }
  /** What can be done to something in Continue watching or Next up. */
  ask(item, row) {
    const place = item.Type === 'Episode' ? 'show' : item.Type === 'Movie' ? 'movie' : 'video', isWatching = row === 'resume'
    open(new Menu(item.Type === 'Episode' ? item.SeriesName || item.Name : item.Name, [item.Type === 'Episode' ? text.code(item) : text.year(item), item.Type === 'Episode' ? item.Name : '', text.place(item) ? text.left(text.seconds(item) - text.place(item)) : ''].filter(Boolean).join(' · '), [
      item.Type === 'Episode' && !item.SeriesId ? null : [`Go to ${place}`, () => show(item.Type === 'Episode' ? showOf(item) : item)],
      [text.place(item) ? 'Resume' : 'Play', () => play(item)],
      text.place(item) ? ['Play from the start', () => play(item, { from: 0 })] : null,
      ['Mark as watched', () => this.withdraw(item, row, () => this.each(item, (id) => app.client.setPlayed(id, true)))],
      [`Remove from ${isWatching ? 'Continue watching' : 'Next up'}`, () => {
        // What's left of a half-watched episode would only move over to the row below.
        if (!isWatching || item.Type === 'Episode') remembered.hide(item)
        if (isWatching) this.withdraw(item, row, () => this.each(item, (id) => app.client.setPosition(id, 0)), () => remembered.unhide(item)); else this.show(this.data, true)
      }],
    ], close))
  }
  /** It's gone at once, and back if the server refuses. */
  withdraw(item, row, send, undo) {
    const { client } = app, key = `${row} ${item.Id}`
    withdrawn().add(key)
    this.show(this.data, true)
    send().then(() => { if (client !== app.client) return; changed(); return this.load(true) }, () => { if (client !== app.client) return; withdrawn().delete(key); if (undo) undo(); this.show(this.data, true) })
  }
  /** Jellyfin 10.8 keeps a place for every file of a title, and the row shows one of them. */
  async each(item, send) {
    const { client } = app, all = client.isModern ? [] : (await client.resume()).filter((x) => x.Id !== item.Id && titleKey(x) === titleKey(item))
    for (const one of [item].concat(all)) { if (client !== app.client) return; await send(one.Id) }
  }
  /** The first screen of each library, and the pictures further along the rows. */
  prepareOthers() {
    if (this.isPrepared) return
    this.isPrepared = true
    const { client } = app
    idle(() => {
      if (client !== app.client) return
      for (const row of Object.keys(this.rows).map((id) => this.rows[id])) for (const item of row.items.slice(4, 12)) art.prefetch(art.find(row.draw(item).picture, row.size.width, false))
      buildLibraries().catch(() => {}).then(() => client === app.client && makePictures()).catch(() => {})
    }, 2500)
  }
}

/** What couldn't be fetched stays as it was in `old`. `early` hears of what's in while there's more to come. The libraries that only `views` knows are asked about once it's there. The rows that are in `came` stay without being asked for, and those that come this time are added to it. */
async function homeData(old, early, views, came = new Set(), current = () => true) {
  const { client } = app, before = old || { resume: [], next: [], shelves: [] }, order = { movies: 0, tvshows: 1, homevideos: 3, musicvideos: 5 }, wants = (section) => prefs.homeSections.includes(section)
  const asked = {}, isPart = came.size > 0, rows = { audio: before.audio, resume: before.resume, next: before.next, recordings: before.recordings }
  for (const x of before.shelves) rows[x.id] = x.items
  if (wants('continueWatching')) {
    if (!came.has('resume')) asked.resume = client.resume()
    // A new first row may change which episodes belong in the next one.
    if (!came.has('resume') || !came.has('next')) asked.next = client.nextUp(null, { days: prefs.nextUpDays, rewatches: prefs.nextUpRewatching })
  }
  const live = () => libraries().some((x) => x.CollectionType === 'livetv')
  const sources = () => libraries().filter((x) => !['livetv', 'boxsets', 'playlists', 'folders'].includes(x.CollectionType))
    .map((x, i) => ({ id: x.Id, name: x.Name, get: () => client.latest(x), rank: (order[x.CollectionType] == null ? 2 : order[x.CollectionType]) * 1000 + i })).sort((a, b) => a.rank - b.rank)
    .concat(live() ? { id: 'live', name: 'Live TV', get: () => client.channels().then((list) => list.slice(0, 20)) } : [])
  // What's off is kept as it was, for when it's on again.
  const askMore = () => {
    const now = {}
    for (const x of sources()) if (!asked[x.id] && !came.has(x.id) && wants(x.id === 'live' ? 'liveTV' : 'latest')) now[x.id] = asked[x.id] = x.get()
    if (!asked.audio && !came.has('audio') && wants('resumeAudio') && libraries().some((x) => ['music', 'audiobooks', 'books'].includes(x.CollectionType))) now.audio = asked.audio = client.resume('Audio')
    if (!asked.recordings && !came.has('recordings') && live() && wants('recordings')) now.recordings = asked.recordings = client.recordings()
    return now
  }
  const made = () => {
    const resume = withoutVersions(rows.resume), seen = resume.map((x) => x.Id)
    return { ...(rows.audio ? { audio: rows.audio } : {}), resume, next: rows.next.filter((x) => !seen.includes(x.Id)), shelves: sources().map((x) => ({ id: x.id, name: x.name, items: rows[x.id] || [] })).filter((x) => x.items.length), recordings: rows.recordings }
  }
  const has = (data) => (data.audio || []).length || data.shelves.length || (data.recordings || []).length || ['resume', 'next'].some((row) => data[row].some((x) => isShown(x, row)))
  askMore()
  const failed = await gather(asked, rows, () => { const data = made(); if (has(data)) early(data) }, views.then(() => current() ? askMore() : {}, () => ({})))
  // The channels are still the same, but there's something else on them by now.
  if (failed.live && rows.live) rows.live = rows.live.map((x) => Object.assign({}, x, { CurrentProgram: undefined }))
  const data = made(), names = Object.keys(failed), expired = names.find((x) => failed[x].status === 401 && (x === 'resume' || x === 'next'))
  // The rows that are there say nothing about the server this time, but the libraries do.
  const isAway = names.length && names.length === Object.keys(asked).length && !(isPart && await views.then(() => true, (e) => !e.isAway))
  if (expired || isAway || (names.length && !has(data))) throw failed[expired || names.find((x) => failed[x].isAway) || names[0]]
  for (const x of Object.keys(asked)) if (!failed[x] || !failed[x].isAway) came.add(x)
  // Those that the server couldn't be asked for come by themselves once it's back.
  return names.some((x) => failed[x].isAway) ? Object.assign(data, { isShort: true }) : data
}

const titleKey = (item) => (item.Type === 'Episode' ? (item.IndexNumber == null ? item.Id : [item.SeriesId || item.SeriesName, item.ParentIndexNumber, item.IndexNumber].join('/')) : [item.Type, item.Name, item.ProductionYear].join('/'))
/** Jellyfin 10.8 lists a title once for each of its files that was started. The one with the progress is the one to carry on. */
export function withoutVersions(items) {
  const best = new Map()
  for (const item of items) {
    const key = titleKey(item)
    if (!best.has(key) || (!text.place(best.get(key)) && text.place(item))) best.set(key, item)
  }
  return Array.from(best.values())
}

// Lists

const PAGE = 100
const listKey = (query, key) => 'list ' + (key || JSON.stringify(query))
const firstPage = (query) => app.client.items({ startIndex: 0, limit: PAGE, ...query })
/** A heading over a grid of everything a query finds. */
export class ListPage extends Page {
  constructor(name, query, { className = '', key } = {}) {
    super(`list ${className}`)
    this.name = name
    this.query = query
    this.key_ = key
    this.build()
  }
  build() {
    this.scroll.style.paddingTop = this.hasBar ? '0' : '96px'
    this.scroll.appendChild(h('div', 'head', h('h1', '', this.name)))
  }
  shown(isNew) {
    // One that was made ahead gets ready for its title only now.
    if (isNew && this.grid && this.line === this.grid) this.grid.focus()
    clearTimeout(this.soon)
    if (isNew && this.grid) this.getRest()
    if (isNew || !this.grid) this.load(); else this.soon = setTimeout(() => this.again(), 600)
  }
  hidden() {
    cancelReady()
    clearTimeout(this.soon)
    if (this.stopLooking) this.stopLooking()
    if (this.stopGetting) this.stopGetting()
  }
  /** What was watched on the way may have changed. */
  async again() { try { await this.load() } catch (e) { /* What's there stays. */ } }
  async load() {
    const query = this.query
    try {
      const found = await load(listKey(query, this.key_), () => firstPage(query), (first, isCopy) => { if (query === this.query && app.pages.includes(this)) this.show(first, isCopy) }, { keeps: !!this.key_, freshFor: 20000 })
      if (query !== this.query) return
      // It can be what was there already.
      if (found === this.shownList) this.shown_ = query
      retry(this)
      this.fillGaps()
    } catch (e) {
      if (query !== this.query) return
      const isKnown = this.shown_ === query
      // An empty list is still that. What's said now has to go again, also when the same list comes.
      if (!this.grid && !isKnown) { this.shownList = null; this.say(e.message) }
      // A random order is a new one each time, and someone may be looking at this one.
      if (!this.grid || !isKnown || query.sortBy !== 'Random') retry(this, e, () => this.load())
    }
  }
  /** The server is there, so what didn't come further down can be asked for again. */
  fillGaps() { if (this.grid) for (const page of this.grid.lost.splice(0)) this.grid.need(page * PAGE) }
  say(words) {
    if (this.note && this.said === words) return
    this.said = words
    if (this.note) this.note.remove()
    this.note = this.scroll.appendChild(arrive(h('h2', 'quiet', words)))
  }
  show(first, isCopy) {
    if (first === this.shownList) {
      // Whatever was picked, it's the same list, and what's new comes into it. A random order is a new one each time it's picked.
      if (this.query.sortBy !== 'Random') this.shown_ = this.query
      return
    }
    this.shownList = first
    if (this.note) { this.note.remove(); this.note = null }
    const count = Math.max(first.TotalRecordCount || 0, first.Items.length)
    if (this.grid && count && this.shown_ === this.query && this.grid.shape === (this.shape || shapeOf(first.Items[0]))) return this.renew(first.Items, count)
    const isOther = this.shown_ !== this.query, hadFocus = this.grid && this.line === this.grid
    this.shown_ = this.query
    if (this.grid) this.drop(this.grid)
    this.grid = null
    // Another one starts from the top. It can come long after it was picked, when someone has gone down the one before.
    if (isOther) this.keptAt = 0
    if (!count) return this.say('Nothing here')
    const query = this.query, shape = this.shape || shapeOf(first.Items[0])
    const grid = new Grid({
      shape, draw: (item) => cardFor(item)(item), open: show, focused: (item, next) => { if (app.pages.includes(this)) { pointedAt(item, next); this.lookAhead() } },
      need: (i) => {
        const page = Math.floor(i / PAGE), { asked, lost } = grid
        if (asked[page]) return
        asked[page] = app.client.items(Object.assign({}, query, { startIndex: page * PAGE, limit: PAGE })).then((more) => {
          more.Items.forEach((item, n) => { grid.items[page * PAGE + n] = item })
          grid.fill(page * PAGE, (page + 1) * PAGE)
          retry(this, null, null, grid)
          if (lost.length) this.fillGaps()
        }, (e) => {
          asked[page] = null
          const at = lost.indexOf(page)
          if (!e.isAway) {
            // The server is there and won't give this one, which is no reason for the others to wait.
            if (at < 0) return
            lost.splice(at, 1)
            retry(this, null, null, grid)
            return this.fillGaps()
          }
          if (at < 0) lost.push(page)
          // The first one finds out when the server is back. Going on down asks for it too, which says nothing about how long to wait.
          if (page === lost[0] && grid === this.grid && !grid.retrying) retry(this, e, () => grid.need(i), grid)
        })
      },
    })
    grid.asked = {}
    grid.lost = []
    grid.at = this.keptAt || 0
    shortcut(grid)
    this.grid = this.add(grid)
    grid.set(first.Items.slice(), count)
    if (!isCopy) arrive(grid.el)
    if (hadFocus || this.at < 0) this.focus(grid)
    this.getRest()
  }
  /** The rest of a list of a usual length, so that going down never catches up with it. */
  getRest() {
    const { grid } = this
    if (this.stopGetting) this.stopGetting()
    if (grid.count > PAGE && grid.count <= 2000) this.stopGetting = idle(() => { for (let i = PAGE; i < grid.count; i += PAGE) grid.need(i) }, 600)
  }
  /** The same list again, with what has changed on the server. Focus stays on the title it's on. */
  renew(items, count) {
    const { grid } = this, id = (grid.items[grid.at] || {}).Id, at = items.findIndex((x) => x.Id === id)
    if (at >= 0) grid.at = at
    grid.asked = {}
    grid.set(items.concat(count === grid.count ? grid.items.slice(items.length) : []), count)
    this.getRest()
  }
  /** The pictures of the rows after those that are drawn. */
  lookAhead() {
    if (this.stopLooking) this.stopLooking()
    this.stopLooking = idle(() => {
      const { grid } = this, from = (Math.floor(grid.at / grid.columns) + 4) * grid.columns
      for (const item of grid.items.slice(from, from + grid.columns * 4).reverse()) if (item) art.prefetch(art.find(grid.draw(item).picture, grid.size.width, false))
    }, 250)
  }
  drop(line) { if (line === this.grid) this.keptAt = line.at; super.drop(line) }
  back() { if (this.grid && this.line === this.grid && this.grid.at >= this.grid.columns) { this.grid.at %= this.grid.columns; this.grid.focus(); this.reveal(); return true } return false }
}

const SORTS = [['Name', 'SortName', false], ['Date added', 'DateCreated,SortName', true], ['Release date', 'PremiereDate,ProductionYear,SortName', true], ['Rating', 'CommunityRating,SortName', true], ['Length', 'Runtime,SortName', false], ['Random', 'Random', false], ['Critics', 'CriticRating,SortName', true], ['Age rating', 'OfficialRating,SortName', false], ['Last played', 'DatePlayed,SortName', true]]
const KEEPS = [['All', ''], ['Unwatched', 'IsUnplayed'], ['Watched', 'IsPlayed'], ['Favorites', 'IsFavorite'], ['In progress', 'IsResumable']]
const TYPES = { music: 'MusicAlbum', movies: 'Movie', tvshows: 'Series', musicvideos: 'MusicVideo', boxsets: 'BoxSet', playlists: 'Playlist' }

const usualQuery = (library) => {
  const types = TYPES[library.CollectionType]
  return Object.assign({ parentId: library.Id, sortBy: types ? 'SortName' : 'IsFolder,SortName' }, types ? { recursive: true, includeItemTypes: types } : {})
}
const libraryOptionsKey = (library) => 'library options ' + accountKey(app.account) + '/' + library.Id
const libraryOptions = (library) => Object.assign({ sort: 0, keep: 0, genre: null, filters: {} }, read(libraryOptionsKey(library)))
function libraryListing(library, picked = libraryOptions(library)) {
  const { sort, keep, genre, descending, filters } = picked, query = usualQuery(library)
  if (picked.type) query.includeItemTypes = picked.type
  // A show is as new as its newest episode, as it is on the home page.
  if (sort || descending) Object.assign(query, { sortBy: sort === 1 && query.includeItemTypes === 'Series' ? 'DateLastContentAdded,SortName' : SORTS[sort][1], sortOrder: (descending == null ? SORTS[sort][2] : descending) ? 'Descending' : 'Ascending' })
  const flags = new Set()
  if (keep) flags.add(KEEPS[keep][1])
  if (filters.favorite) flags.add('IsFavorite')
  if (filters.resumable) flags.add('IsResumable')
  if (flags.size) query.filters = Array.from(flags).join(',')
  for (const key of ['is4K', 'hasSubtitles']) if (filters[key]) query[key] = true
  for (const key of ['tags', 'years', 'officialRatings']) if (filters[key]) query[key] = filters[key].join(key === 'years' ? ',' : '|')
  if (genre) query.genreIds = genre.Id
  const key = sort || descending || keep || genre || picked.type || Object.keys(filters).length ? null : `library ${library.Id}`
  return { query, key, picked }
}

function prepareLibrary(id) {
  const { client } = app, library = app.libraries.find((x) => x.Id === id)
  if (!library || library.CollectionType === 'livetv') return Promise.resolve()
  const { query, key } = libraryListing(library), name = listKey(query, key)
  return prepare(name, () => firstPage(query), { keeps: !!key }).then((first) => {
    if (first && client === app.client) for (const item of first.Items.slice(0, 28).reverse()) art.prefetch(art.find(cardFor(item)(item).picture, shapeOf(item) === 'wide' ? wideWidth() : posterWidth(), false))
    return first && { first, name }
  })
}

// Making a library's page takes the TV far longer than showing it, so each is made once, ahead of time, and used again.
const built = new Map()
const signOf = () => JSON.stringify([accountKey(app.account), app.account.userName, prefs.cardSize, prefs.textSize, prefs.showsNames, prefs.showsWatchedMarks, libraries().map((x) => x.Id + x.Name)])
function libraryPage(library, preparedName) {
  const listing = libraryListing(library), name = listKey(listing.query, listing.key)
  // The viewer may have changed the options while the request was in flight.
  if (preparedName && preparedName !== name) return null
  const known = built.get(library.Id)
  if (known && known.sign === signOf() && !known.isOther && !app.pages.includes(known) && listKey(known.query, known.key_) === name) { known.reset(); return known }
  const page = new LibraryPage(library, listing)
  page.sign = signOf()
  built.set(library.Id, page)
  return page
}
export async function buildLibraries() {
  const { client } = app
  for (const library of libraries()) {
    if (library.CollectionType === 'livetv') continue
    const prepared = await prepareLibrary(library.Id)
    await still(900)
    if (client !== app.client) return
    if (app.player || !prepared || app.pages.some((x) => x instanceof LibraryPage)) continue
    const page = libraryPage(library, prepared.name)
    if (!page) continue
    page.addBar()
    page.show(prepared.first, true)
  }
}

/** Goes through the libraries once, so that the server has every picture in the sizes Bloom shows. After that it only does so when there are more titles. */
async function makePictures() {
  const { client } = app, key = `made ${client.base}`, made = read(key) || {}, all = []
  for (const library of libraries()) {
    if (!TYPES[library.CollectionType] || library.CollectionType === 'playlists') continue
    const { TotalRecordCount: count } = await client.items(Object.assign({}, usualQuery(library), { limit: 1 }))
    if (!count || made[library.Id] === count) continue
    const items = []
    while (items.length < Math.min(count, 3000)) {
      const more = (await client.items(Object.assign({}, usualQuery(library), { startIndex: items.length, limit: 200, enableTotalRecordCount: false }))).Items
      if (!more.length) break
      items.push(...more)
    }
    all.push({ library, count, items })
  }
  if (client !== app.client) return
  const known = (wanted) => (typeof wanted === 'string' ? wanted : null)
  for (const { items } of all) art.make(items.map((x) => known(cardFor(x)(x).picture)))
  for (const { library, count, items } of all) {
    const urls = []
    for (const x of items) if (['Movie', 'Series'].includes(x.Type)) urls.push(known(art.backdrop(x, 1920)), known(art.logo(x, 760)))
    art.make(urls, () => { made[library.Id] = count; write(key, made) })
  }
}

export class LibraryPage extends ListPage {
  constructor(library, { query, key, picked } = libraryListing(library)) {
    super(library.Name, query, { key })
    this.library = library
    this.optionsKey = libraryOptionsKey(library)
    this.picked = picked
    this.showChoices()
  }
  get hasBar() { return true }
  build() {
    super.build()
    // Added to the page before its heading, where the bar goes.
  }
  addBar() {
    if (this.bar) return
    this.bar = barFor(this.library.Id)
    this.places.clear()
    this.lines.unshift(this.bar)
    if (this.at >= 0) this.at++
    this.scroll.insertBefore(this.bar.el, this.scroll.firstChild)
  }
  shown(isNew) {
    this.addBar()
    watch(this.bar)
    super.shown(isNew)
  }
  preferencesChanged(keys) { if (isAboutLibraries(keys)) renewBar(this, this.library.Id) }
  /** As new, to be opened once more. */
  reset() {
    if (this.opened) this.showChoices()
    if (this.line) this.line.blur()
    this.wasUsed = false
    this.at = -1
    this.keptAt = 0
    this.bar.at = Math.max(0, this.bar.list.findIndex((x) => x.isOn && x.isOn()))
    if (this.choices) this.choices.at = 0
    this.scrollTo(0)
    if (this.grid) { this.grid.reset(); this.focus(this.grid) }
  }
  async load() {
    if (this.library && this.library.CollectionType === 'livetv') {
      try { const list = await app.client.channels(); this.show({ Items: list, TotalRecordCount: list.length }); retry(this) } catch (e) { if (!this.grid) this.say(e.message); retry(this, e, () => this.load()) }
      return
    }
    return super.load()
  }
  // Keep the basic choices one press away. The longer lists come from this library.
  async filters() {
    const { client } = app, { library, picked } = this, filters = picked.filters
    const active = (key) => filters[key] || []
    const set = (key, value) => {
      const next = { ...filters }
      if (Array.isArray(value) ? value.length : value) next[key] = value
      else delete next[key]
      this.pick({ filters: next })
    }
    const flag = (key, name) => [(filters[key] ? '✓  ' : '') + name, () => set(key, !filters[key])]
    const list = [
      library.CollectionType === 'movies' && flag('is4K', '4K'),
      ['movies', 'tvshows'].includes(library.CollectionType) && flag('hasSubtitles', 'Has subtitles'),
      picked.keep !== 3 && flag('favorite', 'Favorites'),
      picked.keep !== 4 && flag('resumable', 'In progress'),
    ]
    const menu = open(new Menu('Filters', library.Name, list.concat([['Clear filters', () => this.pick({ keep: 0, genre: null, filters: {} })]]), close))
    const query = { userId: client.user, parentId: library.Id, includeItemTypes: this.query.includeItemTypes }
    let data
    try { data = await client.get('/Items/Filters', query) } catch (e) { data = {} }
    if (top() !== menu || app.client !== client) return
    for (const [key, field, name] of [['officialRatings', 'OfficialRatings', 'Age rating'], ['years', 'Years', 'Year'], ['tags', 'Tags', 'Tag']]) {
      const chosen = active(key), all = Array.from(new Set(chosen.concat(data[field] || [])))
      if (!all.length) continue
      if (key === 'years') all.sort((a, b) => b - a)
      const choose = () => open(new Menu(name, library.Name, all.map((value) => {
        const on = chosen.includes(value)
        return [(on ? '✓  ' : '') + value, () => set(key, on ? chosen.filter((x) => x !== value) : chosen.concat(value))]
      }), close))
      menu.add(new Buttons([button(name + (chosen.length ? ' (' + chosen.length + ')' : ''), () => { close(); choose() })]), menu.lines[menu.lines.length - 1])
    }
  }
  showChoices(which) {
    const types = TYPES[this.library.CollectionType], { sort, keep, genre } = this.picked
    let list, ask
    if (this.library.CollectionType === 'livetv') {
      if (!this.choices) this.choices = this.add(new Buttons([button('Guide', () => openGuide(this.library))], 'choices'), this.grid)
      return
    }
    if (!types) return
    if (!which) {
      list = [button(SORTS[sort][0], () => this.showChoices('sort')), button(KEEPS[keep][0], () => this.showChoices('keep')), button(genre ? genre.Name : 'Any genre', () => this.showChoices('genre'))]
      const count = Object.keys(this.picked.filters).length
      list.push(button(count ? 'Filters (' + count + ')' : 'Filters', () => this.filters()))
      if (this.library.CollectionType === 'music') {
        const modes = [['Albums', 'MusicAlbum'], ['Artists', 'MusicArtist'], ['Songs', 'Audio']]
        list.push(button((modes.find((x) => x[1] === this.query.includeItemTypes) || modes[0])[0], () => open(new Menu('Music', this.library.Name, modes.map(([name, type]) => [name, () => this.pick({ type })]), close))))
      }
    } else if (which === 'sort') {
      const desc = this.picked.descending == null ? SORTS[sort][2] : this.picked.descending
      list = SORTS.map((x, i) => button(x[0] + (i === sort && x[1] !== 'Random' ? desc ? ' ↓' : ' ↑' : ''), () => this.pick({ sort: i, descending: i === sort ? !desc : x[2] }), () => i === sort))
    }
    else if (which === 'keep') list = KEEPS.map((x, i) => button(x[0], () => this.pick({ keep: i }), () => i === keep))
    else {
      const any = button('Any genre', () => this.pick({ genre: null }), () => !genre)
      list = [any]
      ask = () => load(`genres ${this.library.Id}`, () => app.client.genres(this.library.Id, types), (genres) => {
        if (this.opened !== 'genre') return
        this.choices.set([any].concat(genres.map((x) => button(x.Name, () => this.pick({ genre: x }), () => genre && genre.Id === x.Id))))
        this.choices.refresh()
        const on = this.choices.list.findIndex((b) => b.isOn())
        if (this.choices.hasFocus && on > 0) { this.choices.at = on; this.choices.focus() }
      }, { freshFor: 600000 }).then(() => retry(this, null, null, this.choices), (e) => retry(this, e, () => { if (this.opened === 'genre') ask() }, this.choices))
    }
    const last = this.opened
    this.opened = which || null
    if (!this.choices) this.choices = this.add(new Buttons(list, 'choices'), this.grid)
    else {
      const on = which ? list.findIndex((b) => b.isOn()) : { sort: 0, keep: 1, genre: 2 }[last] || 0
      this.choices.at = Math.max(0, on)
      this.choices.set(list)
    }
    this.choices.el.classList.toggle('open', !!which)
    if (last !== undefined) arrive(this.choices.strip, 220)
    this.choices.refresh()
    // Those that are known already come at once, and go where the words are by now.
    if (ask) ask()
  }
  pick(change) {
    this.picked = { ...this.picked, ...change }
    write(this.optionsKey, this.picked)
    const { query, key } = libraryListing(this.library, this.picked)
    this.query = query
    this.key_ = key
    this.isOther = true
    this.showChoices()
    this.keptAt = 0
    if (this.grid) this.grid.at = 0
    startOver(this)
    this.load()
  }
  show(first, isCopy) {
    super.show(first, isCopy)
    // Until a button is pressed, focus belongs to the titles, however long they took.
    if (!this.wasUsed && this.grid && this.line !== this.grid) this.focus(this.grid)
  }
  key(key) {
    this.wasUsed = true
    if (key === 'up' && this.line === this.choices && this.opened) { this.showChoices(); return true }
    if (key === 'down' && this.line === this.choices && this.opened) this.showChoices()
    return super.key(key)
  }
  back() {
    if (this.opened) { this.showChoices(); return true }
    if (super.back()) return true
    if (this.line !== this.bar) { this.wasUsed = true; return this.focus(this.bar, 0) }
    return false
  }
}

// Search

class Input {
  constructor(placeholder, changed, done) {
    this.el = h('input')
    this.el.type = 'text'
    this.el.placeholder = placeholder
    this.el.setAttribute('autocomplete', 'off')
    this.el.oninput = () => changed(this.el.value)
    this.done = done
    this.isReady = true
  }
  get isTyping() { return document.activeElement === this.el }
  focus() { this.el.classList.add('f'); this.el.focus() }
  blur() { this.el.classList.remove('f'); this.el.blur() }
  get x() { return 200 }
  key(key) { if (key === 'ok') { if (this.isTyping && this.done) this.done(); else this.el.focus(); return true } return key === 'left' || key === 'right' }
}
export { Input }
/** The keyboard covers half the screen, so it only comes by itself when there's nothing else to see. After that OK brings it. */
class SearchInput extends Input {
  focus() { this.el.classList.add('f'); if (this.isEager) { this.isEager = false; this.el.focus() } }
}

const RECENT_TYPES = [...MUSIC, 'Photo', 'PhotoAlbum', 'Book', 'Playlist', 'Recording', 'Movie', 'Series', 'Episode', 'Person', 'BoxSet', 'Video', 'MusicVideo', 'TvChannel']
const recents = () => remembered.memory().recent.filter((x) => x.words || RECENT_TYPES.includes(x.type))
export class SearchPage extends Page {
  constructor() {
    super('search')
    this.rows = {}
    this.words = ''
    /** Two parts of it that are asked for apart from what's searched for. */
    this.hints = {}
    this.past = {}
    this.input = new SearchInput('Search', (words) => this.changed(words), () => { this.input.el.blur(); if (this.words && this.lines.some((x) => x instanceof Row)) remembered.searched(this.words); this.key('down') })
  }
  shown() {
    this.reveal(true)
    if (!this.bar) {
      this.bar = this.add(barFor('search'))
      this.add(this.input)
      this.input.isEager = !recents().length
      this.focus(this.input)
      remembered.refresh().then(() => { if (!this.words && app.pages.includes(this)) this.showRecent() })
      this.suggest()
    } else if (this.hints.misses) this.suggest()
    if (!this.words) this.showRecent(); else if (this.misses) this.find(this.words)
  }
  /** The server makes them up anew each time. Those on the screen stay, and the new ones are for the next time. */
  suggest() {
    load('suggestions', tasteSuggestions, (list) => { if (this.suggested && this.suggested.length) return; this.suggested = list; if (!this.words) this.showRecent() }, { keeps: true, freshFor: 3600000 })
      .then(() => retry(this, null, null, this.hints), (e) => { if (!this.suggested) retry(this, e, () => this.suggest(), this.hints) })
  }
  /** What was opened from here or searched for before, for as long as nothing has been typed. */
  showRecent() {
    const all = recents(), ids = all.filter((x) => x.item).map((x) => x.item), known = this.known || (this.known = new Map((read(`page recent ${accountKey(app.account)}`) || []).map((x) => [x.Id, x])))
    const items = all.filter((x) => x.item).map((x) => known.get(x.item) || { Id: x.item, Name: x.name, Type: x.type })
    this.show([['Recent', items, 'poster', recentCard, (x) => this.ask(x)], ['Suggested', this.suggested || [], 'poster', posterCard]].filter((x) => x[1].length))
    this.showWords(all.filter((x) => x.words).map((x) => x.words))
    if (!ids.length || this.askedFor === ids.join()) return
    this.askedFor = ids.join()
    load('recent', () => app.client.items({ ids: ids.join(), enableTotalRecordCount: false }).then((x) => x.Items), (list) => {
      list.forEach((x) => known.set(x.Id, x))
      if (!this.words && app.pages.includes(this)) this.showRecent()
    }, { keeps: true }).then(() => retry(this, null, null, this.past), (e) => { this.askedFor = null; retry(this, e, () => { if (!this.words) this.showRecent() }, this.past) })
  }
  /** Words are a line of their own, over the titles. */
  showWords(list) {
    const drawn = JSON.stringify(list)
    if (this.drawnWords === drawn) return
    this.drawnWords = drawn
    if (!list.length) { if (this.wordLine) { const line = this.wordLine; this.wordLine = null; if (this.line === line) this.focus(this.input); this.drop(line) } return }
    const buttons = list.map((words) => ({ el: h('div', 'button', icon('search'), words), run: () => { this.input.el.value = words; this.focus(this.input); remembered.searched(words); this.find(words) }, hold: () => this.askWords(words) }))
    if (this.wordLine) this.wordLine.set(buttons)
    else this.wordLine = this.add(new Buttons(buttons, 'recent'), this.lines[this.lines.indexOf(this.input) + 1])
  }
  askWords(words) {
    open(new Menu(words, 'Search', [
      ['Remove from Recent', () => { remembered.forget(remembered.idOf({ words })); this.showRecent() }],
      ['Clear Recent', () => { remembered.forgetAll(); this.showRecent() }],
    ], close))
  }
  ask(item) {
    open(new Menu(item.Name, recentCard(item).line, [
      [item.Type === 'TvChannel' ? 'Watch' : 'Open', () => this.open(item)],
      ['Remove from Recent', () => { remembered.forget(item.Id); this.showRecent() }],
      ['Clear Recent', () => { remembered.forgetAll(); this.showRecent() }],
    ], close))
  }
  open(item) {
    const { words } = this, { client } = app
    show(item)
    if (item.Seerr) return
    // Its turn to be first comes once another page is over this one.
    setTimeout(() => { if (app.client === client) remembered.opened(item, words) }, 400)
  }
  hidden() { cancelReady() }
  closed() { clearTimeout(this.timer) }
  changed(words) {
    clearTimeout(this.timer)
    this.timer = setTimeout(() => this.find(words.trim()), 220)
  }
  async find(words) {
    let problem = null
    const isAgain = this.shownFor === words
    if (words !== this.words) startOver(this)
    this.words = words
    if (!words) return this.showRecent()
    const { client } = app, quiet = (p) => p.then((x) => x.Items || x, (e) => { if (e.isAway) problem = e; return null })
    const items = (types, limit = 24) => quiet(client.items({ searchTerm: words, recursive: true, includeItemTypes: types, limit, enableTotalRecordCount: false }))
    const found = { Explore: [] }, asked = { Movies: items('Movie'), Shows: items('Series'), Episodes: items('Episode', 12), People: quiet(client.people(words)), Collections: items('BoxSet'), Videos: items('MusicVideo,Video', 12) }
    const kinds = libraries().map((x) => x.CollectionType)
    const extra = []
    const group = (name, types, shape, draw) => { asked[name] = items(types, 16); extra.push([name, shape, draw]) }
    if (kinds.some((x) => ['music', 'audiobooks', 'books'].includes(x))) {
      group('Albums', 'MusicAlbum', 'square', audioCard)
      group('Artists', 'MusicArtist', 'square', audioCard)
      group('Tracks', 'Audio,AudioBook', 'square', audioCard)
    }
    if (kinds.includes('books')) group('Books', 'Book', 'poster', posterCard)
    if (kinds.some((x) => ['photos', 'homevideos', 'homevideosandphotos'].includes(x))) group('Photos', 'Photo,PhotoAlbum', 'square', posterCard)
    if (kinds.includes('livetv')) group('Live TV', 'TvChannel,Recording', 'wide', wideCard)
    if (kinds.includes('playlists')) group('Playlists', 'Playlist', 'wide', wideCard)
    const rows = () => [['Movies', 'poster', posterCard], ['Shows', 'poster', posterCard], ['Episodes', 'wide', watchCard], ['People', 'person', personItem], ['Collections', 'poster', posterCard], ['Videos', 'wide', wideCard], ...extra, ['Explore', 'poster', seerrCard]]
      // What a row has stays until there's an answer for it, and when the search is made again also where there's none this time.
      .map(([title, shape, draw]) => [title, found[title] || ((isAgain || !(title in found)) && this.rows[title] && this.rows[title].items), shape, draw]).filter((x) => x[1] && x[1].length)
    // An unavailable request service must never hold up Jellyfin's results or mask a failed search.
    const query = this.query = {}
    const stillHere = () => this.query === query && words === this.words && app.client === client && app.pages.includes(this)
    let complete = false
    searchSeerr(words).then((list) => {
      if (!stillHere() || !list.length) return
      found.Explore = list
      if (complete) this.show(rows())
    })
    await gather(asked, found, () => { const list = rows(); if (stillHere() && list.length) { this.showWords([]); this.show(list) } })
    if (!stillHere()) return
    complete = true
    this.showWords([])
    const isAway = Object.keys(asked).every((x) => !found[x])
    retry(this, isAway ? problem : problem && SHORT, () => { if (words === this.words) this.find(words) })
    if (isAway && !found.Explore.length) { if (!isAgain) this.show([], `${serverName()} isn’t answering`); return }
    this.show(rows(), 'Nothing found')
  }
  show(list, words) {
    for (const name of Object.keys(this.rows)) if (!list.some((x) => x[0] === name)) { const row = this.rows[name]; delete this.rows[name]; if (this.line === row) this.focus(this.input); this.drop(row) }
    if (this.note) { this.note.remove(); this.note = null }
    if (!list.length && words) this.note = this.scroll.appendChild(h('h2', 'quiet', words))
    // The rows that were there stay, with what's in them now. Those for other words begin at the start again.
    const isNew = this.words !== this.shownFor
    this.shownFor = this.words
    list.forEach(([title, items, shape, draw, hold], i) => {
      const row = this.rows[title]
      if (row) { if (isNew && !row.hasFocus && title !== 'Recent') row.rewind(); return row.set(items) }
      const after = list.slice(i + 1).map((x) => this.rows[x[0]]).find(Boolean)
      this.rows[title] = this.add(new Row({ title, items, shape, isNamed: title === 'Recent', draw, open: (x) => this.open(x), hold, focused: pointedAt, sleeps: true }), after)
      shortcut(this.rows[title])
      arrive(this.rows[title].el)
    })
    this.wakeNear()
    this.reveal(true)
  }
  back() { if (this.line === this.input || this.line === this.bar) return false; return this.focus(this.input) }
  preferencesChanged(keys) { if (isAboutLibraries(keys) && this.bar) renewBar(this, 'search') }
}
const KINDS = { Movie: 'Movie', Series: 'Show', Person: 'Person', BoxSet: 'Collection', TvChannel: 'Channel', Video: 'Video', MusicVideo: 'Video' }
const recentCard = (item) => ({ picture: art.poster(item, posterWidth()), title: item.Name, line: item.Type === 'Episode' ? [item.SeriesName, text.code(item)].filter(Boolean).join(' · ') : [KINDS[item.Type], ['Movie', 'Series'].includes(item.Type) ? item.ProductionYear : ''].filter(Boolean).join(' · ') })
const personItem = (item) => ({ picture: art.poster(item, posterWidth()), title: item.Name, line: '' })
