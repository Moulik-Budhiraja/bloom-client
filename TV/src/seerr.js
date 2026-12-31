// Explore and titles outside the library. Only a Jellyfin copy can start playback.
import { app, close, open, swap, top } from './app.js'
import { Buttons, button, h, Page, Row } from './ui.js'
import { TitlePage } from './title.js'
import { external, showDetails } from './details.js'
import { posterCard, show } from './pages.js'
import { connected, connectSeerr, listed, pathFor, seerrCard, seerrGet, similarSeerr } from './seerrClient.js'
import { allowed, openDownloads, requestSeerr, requests, seerrSettings } from './seerrRequests.js'
import { forYou, isDisliked, openCategory, openTaste, tasteCatalog, tastePlan, tasteSuggestions } from './taste.js'
import { categoryId, genres, sources } from './tasteCategories.js'

export { connectSeerr, isConnected, listed, pathFor, searchSeerr, seerrCard, seerrGet, similarSeerr } from './seerrClient.js'
export { openDownloads, requestSeerr, seerrSettings } from './seerrRequests.js'

function categories() {
  const both = (where, query) => ['movie', 'tv'].map((type) => ({ type, path: '/discover/' + (type === 'tv' ? 'tv' : 'movies') + where, query: query(type) }))
  const date = (days) => new Date(Date.now() - days * 86400000).toISOString().slice(0, 10)
  return [
    { name: 'Popular', sources: [{ path: '/discover/trending', query: {} }] },
    { name: 'New', sources: both('', (kind) => {
      const key = kind === 'tv' ? 'firstAirDate' : 'primaryReleaseDate'
      return { sortBy: 'popularity.desc', [key + 'Gte']: date(150), [key + 'Lte']: date(0), voteCountGte: 20 }
    }) },
    { name: 'Coming soon', sources: both('/upcoming', () => ({})) },
    ...Object.keys(genres).map((key) => ({ name: key, kind: 'genre', key })),
    ...Array.from({ length: 8 }, (_, i) => { const key = String(2020 - i * 10); return { name: key + 's', kind: 'decade', key } }),
  ]
}
const unique = (list) => Array.from(new Map(list.filter(Boolean).map((x) => [x.Id, x])).values())
const draw = (item) => item.Seerr ? seerrCard(item) : posterCard(item)

async function entries(category) {
  const queries = category.sources || sources(category)
  const lists = await Promise.all(queries.map(async (q) => {
    try {
      const person = category.kind === 'person'
      const answer = await seerrGet(q.path, person ? null : Object.assign({ page: 1 }, q.query))
      const values = person ? (answer.cast || []).concat(answer.crew || []) : answer.results
      return values.map((x) => listed(x, q.type))
    } catch { return [] }
  }))
  return unique([].concat(...lists)).filter((x) => x.Type !== 'Person')
}

async function dismissals() {
  const { client } = app
  try {
    const saved = await client.get('/DisplayPreferences/bloomrequests', { userId: client.user, client: 'Bloom' })
    return new Set(JSON.parse(saved.CustomPrefs.bloom).dismissed || [])
  } catch { return new Set() }
}

class Explore extends Page {
  constructor() {
    super('list')
    this.client = app.client
    this.scroll.style.paddingTop = '96px'
    this.scroll.appendChild(h('div', 'head', h('h1', '', 'Explore')))
    this.add(new Buttons([button('Your taste', () => openTaste()), button('Downloads', openDownloads), button('Requests settings', seerrSettings)], 'seasons'))
    this.note = this.scroll.appendChild(h('h2', 'quiet', 'Loading…'))
    this.plan = categories()
    this.used = new Set()
    this.owned = new Map()
  }
  get current() { return app.client === this.client && app.pages.includes(this) }
  shown(isNew) {
    if (!isNew) {
      if (this.loadingFirst) return
      const on = !!connected()
      for (const row of this.lines.slice()) if (row.category && (!on || isDisliked(row.category))) {
        for (const item of row.items) this.used.delete(item.Id)
        this.drop(row)
      }
      if (this.ready && on) {
        const kept = new Set(this.lines.filter((x) => x.category).map((x) => categoryId(x.category)))
        this.plan = tastePlan(categories().slice(3)).filter((x) => !kept.has(categoryId(x)))
        this.more()
        return
      }
      this.ready = false
      if (!on) {
        if (this.lines.length === 1) { this.note.style.display = ''; this.note.textContent = 'Your library has no suggestions yet.' }
        return
      }
      this.plan = categories()
    }
    this.loadingFirst = true
    this.load().catch(() => { if (this.current) this.note.textContent = 'Can’t load suggestions.' })
      .then(() => { this.loadingFirst = false })
  }
  append(name, items, category) {
    if (category && (isDisliked(category) || !connected())) return
    const list = items.filter((item) => !(this.hiddenIds && this.hiddenIds.has(item.Id)))
      .map((item) => this.owned.get(pathFor(item)) || item).filter((item) => !this.used.has(item.Id)).slice(0, 20)
    if (!list.length) return
    for (const item of list) this.used.add(item.Id)
    if (category) {
      if (category.kind === 'feed') category.items = list.slice()
      list.push({ Id: 'more', Name: 'See more' })
    }
    this.note.style.display = 'none'
    const row = this.add(new Row({
      title: name, shape: 'poster', items: list, sleeps: true, isNamed: true,
      draw: (x) => x.Id === 'more' ? { title: 'See more' } : draw(x),
      open: (x) => x.Id === 'more' ? openCategory(category) : show(x),
      focused: () => this.more(),
    }))
    row.category = category
    if (this.lines.length === 2 && this.line && !this.line.at && top() === this) this.focus(row)
    else this.wakeNear()
  }
  async load() {
    const here = tasteSuggestions().then((items) => { if (this.current) this.append('From your library', items) }, () => {})
    if (!(await connectSeerr()) || !this.current) {
      await here
      if (this.current) this.note.textContent = 'Your library has no suggestions yet.'
      return
    }
    const initial = this.plan.splice(0, 3), first = Promise.all(initial.map(entries))
    const [library, hidden, lists] = await Promise.all([tasteCatalog().catch(() => []), dismissals(), first, requests().catch(() => [])])
    if (!this.current) return
    this.hiddenIds = hidden
    for (const x of library) if (pathFor(x)) this.owned.set(pathFor(x), x)
    const ranked = await forYou(unique([].concat(...lists)).filter((x) => !hidden.has(x.Id)))
    if (!this.current) return
    this.plan = tastePlan(this.plan)
    this.append('For you', ranked, { kind: 'feed', name: 'For you', key: 'ranked', sources: [].concat(...initial.map((x) => x.sources)) })
    lists.forEach((list, index) => {
      const category = initial[index]
      this.append(category.name, list, Object.assign({ kind: 'feed', key: category.name }, category))
    })
    this.ready = true
    this.note.textContent = 'No suggestions yet.'
    this.more()
  }
  async more() {
    if (!this.ready || this.loading || top() !== this || this.at < this.lines.length - 3) return
    this.loading = true
    // Ask for two shelves as the remote gets near the end, never the whole catalog.
    const before = this.lines.length
    for (let tries = 0; tries < 3 && this.plan.length && top() === this && this.current; tries++) {
      const batch = this.plan.splice(0, 2)
      const lists = await Promise.all(batch.map(entries))
      if (this.current) lists.forEach((items, i) => this.append(batch[i].name, items, batch[i]))
      if (this.lines.length > before) break
    }
    this.loading = false
  }
  key(key) {
    if (key === 'down' && this.at === this.lines.length - 1) this.more()
    return super.key(key)
  }
}

export const openExplore = () => open(new Explore())

async function copyInLibrary(item) {
  if (item.Type === 'Person') return null
  const id = item.ProviderIds.Tmdb, { client } = app
  const { Items } = await client.get('/Items', {
    userId: client.user, recursive: true, includeItemTypes: item.Type, anyProviderIdEquals: 'Tmdb.' + id,
    fields: 'ProviderIds', limit: 8, collapseBoxSetItems: false, excludeLocationTypes: 'Virtual',
  })
  const copy = Items.find((x) => x.Type === item.Type && pathFor(x) === pathFor(item))
  if (copy) return copy
  const idOnServer = item.Seerr.mediaInfo && item.Seerr.mediaInfo.jellyfinMediaId
  if (!/^[a-f\d-]{32,36}$/i.test(idOnServer)) return null
  const found = await client.item(idOnServer)
  return found && found.Type === item.Type && (!pathFor(found) || pathFor(found) === pathFor(item)) ? found : null
}

// TitlePage and the rows which open it both import this module.
export function showSeerr(item) {
  class Listing extends TitlePage {
    get target() { return null }
    getTargetReady() {}
    hum() {}
    showRest() {}
    get current() { return top() === this && app.client === this.client }
    shown() {
      this.client = app.client
      this.load()
    }
    async load(checking = false) {
      const path = pathFor(this.item), person = this.item.Type === 'Person'
      const serial = this.serial = {}
      const current = () => this.current && this.serial === serial
      if (checking) this.facts.textContent = 'Checking library…'
      try {
        if (!path) throw Error('This title has no TMDB number.')
        const [copy, info] = await Promise.all([copyInLibrary(this.item).catch(() => null), seerrGet(path).catch(() => null)])
        if (!current()) return
        if (copy) return swap(new TitlePage(copy))
        if (!info || info.id !== this.item.Seerr.id) throw Error('Couldn’t load details from Seerr.')
        this.item = listed(info, this.item.Seerr.mediaType) || this.item
        this.info = info
        this.data = { seasons: (info.seasons || []).filter((x) => x.seasonNumber > 0) }
        this.problem = null
        this.known = null
        this.behind.set(this.item)
        this.drawFront()
        if (checking) this.facts.textContent = 'This title isn’t in your library yet.'
        if (this.filled) return
        const add = (title, list, shape = 'poster') => {
          const items = unique(list)
          if (items.length) this.add(new Row({ title, items, shape, isNamed: true, draw: seerrCard, open: showSeerr }))
        }
        if (person) {
          const work = await seerrGet(path + '/combined_credits')
          if (!current()) return
          add('Known for', (work.cast || []).concat(work.crew || []).sort((a, b) => (b.voteCount || 0) - (a.voteCount || 0)).map((x) => listed(x)))
        } else {
          const collection = info.collection
          const [similar, parts] = await Promise.all([
            similarSeerr(this.item),
            collection && collection.id ? seerrGet('/collection/' + collection.id).catch(() => null) : null,
          ])
          if (!current()) return
          const roles = info.credits || {}, cast = (roles.cast || []).concat(info.createdBy || [], (roles.crew || []).filter((x) => ['Director', 'Writer', 'Screenplay'].includes(x.job)))
          add('Cast and crew', cast.map((x) => listed(x, 'person')), 'person')
          if (parts && parts.parts) add(collection.name || 'Collection', parts.parts.filter((x) => x.id !== info.id).sort((a, b) => (a.releaseDate || '').localeCompare(b.releaseDate || '')).map((x) => listed(x)))
          add('More like this', similar)
        }
        this.filled = true
        this.wakeNear()
      } catch (error) { if (current()) { this.problem = error.message; this.drawActions() } }
    }
    drawActions() {
      const { item, info } = this, person = item.Type === 'Person', series = item.Type === 'Series', media = (info && info.mediaInfo) || {}
      const request = info && !person && allowed(connected(), series) && (series ? media.status !== 5 : !(media.status >= 2))
      const trailer = ((info && info.relatedVideos) || []).find((x) => x.site === 'YouTube' && x.type === 'Trailer' && /^[\w-]{11}$/.test(x.key))
      this.actions.set([
        this.problem && button('Try again', () => this.load()),
        request && button(series ? 'Request seasons' : 'Request', () => requestSeerr(item)),
        !person && media.status >= 2 && button(media.status >= 4 ? 'Check library' : 'Requested', media.status >= 4 ? () => this.load(true) : openDownloads),
        button('Details', () => showDetails(item)),
        trailer && button('Trailer', () => external('Trailer', 'https://www.youtube.com/watch?v=' + trailer.key)),
        !person && button('Your taste', () => openTaste(item)),
        !info && button('Back', close),
      ])
      if (this.problem) this.facts.textContent = this.problem
    }
  }
  return open(new Listing(item))
}
