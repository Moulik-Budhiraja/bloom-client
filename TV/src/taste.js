// Browse what the account likes. Choose a subject to see titles and tell Bloom to show more or less of it.
import { app, open, top } from './app.js'
import * as art from './art.js'
import { Buttons, button, Grid, h, Page, put, Row } from './ui.js'
import { posterCard, show } from './pages.js'
import { isConnected, listed, pathFor, seerrCard, seerrGet } from './seerrClient.js'
import { categories, categoryId, languageName, sources, studios, themes } from './tasteCategories.js'
import { interests, keyOf, rankSeerr } from './tasteRanking.js'
import { currentTaste, profile, refreshTaste, say, tasteCatalog } from './tasteData.js'

export { tasteCatalog, tasteRequests, tasteSimilar, tasteSuggestions } from './tasteData.js'

const groups = [['Themes', 'theme'], ['Genres', 'genre'], ['People', 'person'], ['Studios', 'studio'], ['Decades and languages', 'decade', 'language']]
const known = (category) => groups.some((group) => group.includes(category.kind))
const match = (category) => (other) => categoryId(category) === categoryId(other)
const preference = (state, category) => state.choices.liked.some(match(category)) ? true : state.choices.disliked.some(match(category)) ? false : null
const tmdb = (path) => path && /^\/[\w.-]+$/.test(path) ? 'https://image.tmdb.org/t/p/w780' + path : null

function heading(page, title) {
  page.scroll.style.paddingTop = '96px'
  const label = h('h1', '', title)
  label.style.cssText = 'max-width:100%;overflow:hidden;text-overflow:ellipsis;white-space:nowrap'
  page.scroll.appendChild(h('div', 'head', label))
  page.note = page.scroll.appendChild(h('h2', 'quiet', 'Loading…'))
}

/** Only a few of the strongest choices need a second lookup. Nothing waits for these before showing the library's own interests. */
async function learn(page, items) {
  const { state } = page, wanted = items.filter((item) => !state.facts.has(keyOf(item)) && (pathFor(item) || /^\/(tv|movie)\/\d+$/.test(item.Id))).slice(0, 24)
  const worker = async () => {
    while (top() === page && app.client === state.client && wanted.length) {
      const item = wanted.shift(), key = keyOf(item)
      try {
        const facts = await seerrGet(pathFor(item) || key)
        if (app.client !== state.client) return
        if (state.facts.size >= 150) state.facts.delete(state.facts.keys().next().value)
        state.facts.set(key, facts)
      } catch (e) { if (e.status !== 404) return }
    }
  }
  await Promise.all([worker(), worker()])
}

export function openTaste(item) {
  if (!app.client) return
  if (item && item.Type === 'Episode' && item.SeriesId) item = { Id: item.SeriesId, Type: 'Series', Name: item.SeriesName || item.Name }
  return open(new TastePage(item && ['Movie', 'Series'].includes(item.Type) ? item : null))
}
export function openCategory(category) { if (app.client) return open(new CategoryPage(category, currentTaste())) }
export const isDisliked = (category) => !!(category && app.client && preference(currentTaste(), category) === false)

/** Look beyond the general Discover lists when Seerr is connected. A late list mustn't hold up Explore. */
export async function forYou(items) {
  const state = currentTaste()
  try { await tasteCatalog() } catch { if (app.client !== state.client) return [] }
  const { liked } = profile(state), taken = new Set(state.items.map(keyOf)), boost = new Map()
  state.requested.forEach((date, key) => taken.add(key))
  if (isConnected()) {
    const queries = []
    for (const { item, weight } of liked) {
      const path = keyOf(item)
      if (!/^\/(movie|tv)\/\d+$/.test(path)) continue
      queries.push({ path: path + '/recommendations', type: item.Type === 'Movie' ? 'movie' : 'tv', weight })
      if (queries.length === 2) break
    }
    const personal = interests(liked, state.facts, state.choices)
    for (const { category } of personal.slice(0, 2)) {
      const source = sources(category)[0]
      if (source) queries.push(Object.assign({ weight: 1 }, source))
    }
    const results = [], jobs = queries.map(async (query) => {
      try {
        const answer = await seerrGet(query.path, query.query)
        const titles = answer.results || (answer.cast || []).concat(answer.crew || [])
        results.push({ query, titles })
      } catch { /* The main lists are still there. */ }
    })
    let timer
    await Promise.race([Promise.all(jobs), new Promise((done) => { timer = setTimeout(done, 1500) })])
    clearTimeout(timer)
    if (app.client !== state.client) return []
    const pool = new Map(items.map((item) => [item.Id ? keyOf(item) : '/' + item.mediaType + '/' + item.id, item]))
    for (const { query, titles } of results) titles.forEach((title, index) => {
      const item = listed(title, query.type)
      if (!item || item.Type === 'Person') return
      const key = keyOf(item)
      if (!pool.has(key)) pool.set(key, item)
      boost.set(key, (boost.get(key) || 0) + query.weight / Math.log2(2 + index / 4))
    })
    items = Array.from(pool.values())
  }
  return rankSeerr(items, liked, state.facts, state.choices, taken, Date.now(), boost)
}

/** Continue Explore with what the account likes and watches, then rotate the other subjects daily. */
export function tastePlan(categories) {
  const state = currentTaste(), { liked, started } = profile(state)
  const plan = [], used = new Set(state.choices.disliked.map(categoryId))
  const append = (category) => {
    if (!category || used.has(categoryId(category))) return
    used.add(categoryId(category))
    plan.push(category)
  }
  const personal = interests(liked, state.facts, state.choices).map((x) => x.category).filter(known)
  const because = liked.filter(({ item, date }) => date && started.has(keyOf(item)) && item.Name && pathFor(item)).slice(0, 9).map(({ item }) => ({
    name: 'Because you watched ' + item.Name, kind: 'feed', key: pathFor(item),
    sources: [{ path: pathFor(item) + '/recommendations', type: item.Type === 'Series' ? 'tv' : 'movie', query: {} }],
  }))
  while (personal.length || because.length) {
    append(personal.shift()); append(personal.shift()); append(because.shift())
  }
  const day = Math.floor(Date.now() / 86400000), names = Object.keys(themes)
  const others = Object.keys(studios).map((key) => ({ kind: 'studio', key, name: studios[key] }))
  for (const key of ['ja', 'ko', 'fr', 'hi', 'es', 'it', 'de', 'sv', 'da', 'zh']) others.push({ kind: 'language', key, name: 'In ' + languageName(key) })
  for (let i = 0; i < names.length; i++) {
    append(categories[i])
    const name = names[(day + i) % names.length]
    append({ kind: 'theme', key: name, name })
    append(others[i])
  }
  return plan
}

class TastePage extends Page {
  constructor(item) {
    super('list')
    this.item = item
    this.state = currentTaste()
    this.rows = new Map()
    heading(this, item ? item.Name : 'Your taste')
  }
  async shown(isNew) {
    if (!isNew) { this.draw(); return }
    const { state } = this
    try {
      if (this.item && !this.item.Seerr) {
        const all = await state.client.item(this.item.Id).catch(() => null)
        if (all && all.Id) this.item = Object.assign({}, this.item, all)
      }
      if (app.client !== state.client || !app.pages.includes(this)) return
      await Promise.all([tasteCatalog(), refreshTaste(state, true)])
    } catch { this.failed = true }
    if (app.client !== state.client || !app.pages.includes(this)) return
    this.draw(true)
    await learn(this, this.item ? [this.item] : profile(state).liked.sort((a, b) => b.weight - a.weight).map((x) => x.item))
    if (top() === this) this.draw()
  }
  draw(loading = false) {
    const { item, state } = this
    const all = item ? categories(item, state.facts.get(keyOf(item)) || item.Seerr).map((category) => ({ category, examples: [item] })) : interests(profile(state).liked, state.facts, state.choices)
    const picture = (item) => {
      const facts = state.facts.get(keyOf(item)) || item.Seerr
      return tmdb(facts && facts.backdropPath) || (item.Id.startsWith('/') || item.Seerr ? null : art.wide(item, 530))
    }
    const used = new Set(), tile = ({ category, examples }) => {
      const suggested = category.kind === 'person' ? [] : examples.map(picture).filter(Boolean)
      const image = category.kind === 'person' ? tmdb(category.picture) : suggested.find((x) => !used.has(x)) || suggested[0]
      if (image) used.add(image)
      const likes = preference(state, category), names = examples.map((x) => { const details = state.facts.get(keyOf(x)) || {}; return x.Name || details.title || details.name }).filter(Boolean)
      const line = likes === false ? 'Not for me' : likes ? 'More like this' : item ? '' : names.join(', ')
      return { Id: categoryId(category), category, view: { title: category.name, picture: image, line } }
    }
    const own = groups.map(([name, ...kinds]) => [name, all.filter((x) => kinds.includes(x.category.kind)).map(tile)])
    if (!item) own.push(['Not for me', state.choices.disliked.filter(known).map((category) => tile({ category, examples: [] }))])
    for (const [name, tiles] of own) {
      const row = this.rows.get(name)
      if (!tiles.length) { if (row) { this.rows.delete(name); this.drop(row) } continue }
      if (row) row.set(tiles)
      else {
        const after = own.slice(own.findIndex(([title]) => title === name) + 1).map(([title]) => this.rows.get(title)).find(Boolean)
        this.rows.set(name, this.add(new Row({
          title: name, shape: name === 'People' ? 'person' : 'wide', items: tiles, sleeps: true,
          draw: (x) => x.view, open: (x) => openCategory(x.category),
        }), after))
      }
    }
    this.note.style.display = this.lines.length ? 'none' : ''
    if (!this.lines.length) put(this.note, loading ? 'Loading…' : this.failed ? 'Can’t reach the server.' : item ? 'No categories for this title.' : 'Your taste shows up here once you’ve watched a few films and shows.')
    this.places.clear()
    if (this.at < 0) this.focusFirst()
    else { this.wakeNear(); this.reveal(true) }
  }
}

/** Keep the library and the results from Seerr in one list, with only one copy of each title. */
class CategoryPage extends Page {
  constructor(category, state) {
    super('list')
    this.category = category
    this.state = state
    heading(this, category.name)
    this.all = []
    this.ids = new Set()
    this.own = new Map(state.items.map((x) => [keyOf(x), x]))
    this.feed = category.kind === 'feed'
    this.queries = (this.feed ? category.sources : sources(category)).map((query) => Object.assign({}, query))
    this.filters = this.add(new Buttons([], 'seasons'))
    this.scroll.insertBefore(this.filters.el, this.note)
    this.grid = this.add(new Grid({ shape: 'poster', draw: (x) => x.Seerr ? seerrCard(x) : posterCard(x), open: show, focused: () => this.nearEnd() }))
    this.options()
  }
  shown(isNew) {
    if (!isNew) return this.nearEnd()
    const { state } = this
    this.append(this.feed ? this.category.items || [] : state.items.filter((x) => categories(x, state.facts.get(keyOf(x))).some(match(this.category))))
    this.more()
  }
  options() {
    const value = preference(this.state, this.category)
    const change = (likes) => { say(this.state, this.category, likes === value ? null : likes); this.options() }
    const pick = (type) => { this.type = type; this.grid.at = 0; this.options(); this.draw(); this.nearEnd() }
    const filter = (name, type) => button(name, () => pick(type), () => this.type === type)
    this.filters.set([
      filter('All'), filter('Movies', 'Movie'), filter('Shows', 'Series'),
      !this.feed && button(value === true ? 'Undo more like this' : 'More like this', () => change(true), () => value === true),
      !this.feed && button(value === false ? 'Allow again' : 'Not for me', () => change(false), () => value === false),
      this.failed && button('Try again', () => this.more()),
    ])
    this.filters.refresh()
  }
  append(items) {
    for (const item of items) {
      if (!item || !['Movie', 'Series'].includes(item.Type)) continue
      const key = keyOf(item)
      if (!this.ids.has(key)) { this.ids.add(key); this.all.push(this.own.get(key) || item) }
    }
    this.draw()
  }
  draw() {
    const items = this.type ? this.all.filter((x) => x.Type === this.type) : this.all
    this.note.style.display = items.length ? 'none' : ''
    if (!items.length) put(this.note, this.loading ? 'Loading…' : this.failed ? 'Can’t load more titles.' : 'No titles here.')
    this.grid.set(items, items.length)
    this.places.clear()
    this.reveal(true)
  }
  nearEnd() {
    if (!this.failed && this.grid.at >= this.grid.count - 18) this.more()
  }
  async more() {
    const queries = this.queries.filter((x) => !x.done && (!this.type || !x.type || x.type === (this.type === 'Series' ? 'tv' : 'movie')))
    if (this.loading || !queries.length || top() !== this || this.state.client !== app.client) return
    this.loading = true
    this.failed = false
    this.options()
    this.draw()
    const batches = await Promise.all(queries.map(async (source) => {
      const page = source.page || 1
      try {
        const credits = this.category.kind === 'person'
        const result = await seerrGet(source.path, credits ? null : Object.assign({ page }, source.query))
        const titles = credits ? (result.cast || []).concat(result.crew || []) : result.results
        source.done = credits || !titles.length || page >= (result.totalPages || 1)
        source.page = page + 1
        return titles.map((x) => listed(x, source.type))
      } catch (e) {
        if (e.status || isConnected()) this.failed = true
        else source.done = true
        return []
      }
    }))
    this.loading = false
    if (this.state.client !== app.client || !app.pages.includes(this)) return
    this.options()
    this.append([].concat(...batches))
  }
}
