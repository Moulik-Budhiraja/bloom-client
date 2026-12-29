import { app, close, retry, startOver } from './app.js'
import { poster } from './art.js'
import { arrive } from './motion.js'
import { show } from './pages.js'
import { utc } from './syncplay.js'
import { isPlayed, runtime, seconds } from './text.js'
import { button, Buttons, h, Page, picture, put } from './ui.js'

const months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December']
const byTitle = (a, b) => (a.Name || '').localeCompare(b.Name || '') || a.Id.localeCompare(b.Id)
function lastPlay(stamp) {
  if (!stamp || !/^\d{4}-\d{2}-\d{2}(T|$)/.test(stamp) || stamp.startsWith('0001-')) return null
  // Date accepts February 30, counting it in March.
  if (new Date(stamp.slice(0, 10)).getUTCDate() !== Number(stamp.slice(8, 10))) return null
  const date = new Date(utc(stamp.length === 10 ? stamp + 'T00:00:00' : stamp))
  return Number.isFinite(date.getTime()) ? date : null
}

class Year {
  constructor(year) {
    this.year = year
    this.movies = this.episodes = this.time = 0
    this.films = []
    this.shows = new Map()
    this.genres = new Map()
    this.counts = months.map(() => 0)
  }
  add(item, month) {
    this.counts[month]++
    this.time += Math.max(0, seconds(item))
    for (const genre of new Set((item.Genres || []).map((name) => name.trim()))) {
      if (genre) this.genres.set(genre, (this.genres.get(genre) || 0) + 1)
    }
    if (item.Type === 'Movie') {
      this.movies++
      if (seconds(item) > 0) {
        // Keep just the three posters, even for a large library.
        this.films.push(item)
        this.films.sort((a, b) => seconds(b) - seconds(a) || byTitle(a, b))
        if (this.films.length > 3) this.films.pop()
      }
    } else {
      this.episodes++
      const { SeriesId: Id, SeriesName: Name, SeriesPrimaryImageTag: Primary } = item
      if (!Id || !Name || !Name.trim()) return
      const entry = this.shows.get(Id) || { item: { Id, Name, Type: 'Series' }, count: 0 }
      entry.count++
      if (Primary) entry.item.ImageTags = { Primary }
      this.shows.set(Id, entry)
    }
  }
  summary() {
    const genre = [...this.genres].sort(([a, n], [b, m]) => m - n || a.localeCompare(b))[0]
    return {
      year: this.year, movies: this.movies, episodes: this.episodes, minutes: Math.round(this.time / 60),
      month: months[this.counts.indexOf(Math.max(...this.counts))], genre: genre && genre[0],
      shows: [...this.shows.values()].sort((a, b) => b.count - a.count || byTitle(a.item, b.item)).slice(0, 3),
      films: this.films,
    }
  }
}

/** An item's play count spans years. Only its last play has a date. */
export async function loadWrapped(client, current) {
  const years = new Map(), seen = new Set(), now = Date.now()
  let start = 0, total
  while (current()) {
    const { Items, TotalRecordCount } = await client.watched(start)
    if (!current()) return
    if (TotalRecordCount != null) total = TotalRecordCount
    if (!Items.length && start >= (total || 0)) break
    const before = seen.size
    for (const item of Items) {
      if (!item.Id || seen.has(item.Id)) continue
      seen.add(item.Id)
      if (!isPlayed(item) || !['Movie', 'Episode'].includes(item.Type)) continue
      const date = lastPlay(item.UserData.LastPlayedDate)
      if (!date || date > now) continue
      const year = date.getFullYear()
      if (!years.has(year)) years.set(year, new Year(year))
      years.get(year).add(item, date.getMonth())
    }
    if (seen.size === before) throw new Error('Couldn’t load the rest of your watch history.')
    start += Items.length
    if (total != null && start >= total) break
  }
  return [...years.values()].sort((a, b) => b.year - a.year).map((year) => year.summary())
}

const plural = (n, word) => n === 1 ? word : word + 's'
const count = (n, word) => n > 0 ? h('p', '', h('strong', '', n.toLocaleString()), ' ' + plural(n, word)) : null
const fact = (label, value) => h('div', '', h('p', 'quiet', label), h('h2', '', value))
const rank = (n, item, info) => ({
  el: h('div', 'button', h('strong', '', n), h('span', '', item.Name || 'Untitled'), h('small', '', info)),
  run: () => show(item),
})

// Keep three complete years in view as the selection moves.
class Years extends Buttons {
  get room() { return 0 }
  resize() { this.bring(this.list[this.at]) }
}

export class WrappedPage extends Page {
  constructor() {
    super('wrapped')
    this.client = app.client
    const name = app.account.userName
    this.heading = h('h1', '', name ? [h('span', '', name), '’s Wrapped'] : 'Your Wrapped')
    this.pictures = []
  }
  shown(isNew) { if (isNew) this.load() }
  closed() { this.client = null; startOver(this); this.clearArt() }
  clearArt() {
    for (const pic of this.pictures) { pic.isGone = true; if (pic.cancel) pic.cancel() }
    this.pictures = []
  }
  async load() {
    const current = () => this.client && app.client === this.client
    if (!current()) return
    clearTimeout(this.retrying)
    this.probe = null
    this.lines = []
    this.at = -1
    put(this.scroll, this.heading, h('div', 'wait on'))
    let years
    try { years = await loadWrapped(this.client, current) } catch (error) {
      if (!current()) return
      put(this.scroll, this.heading, h('p', 'quiet', 'Couldn’t load your watch history.'))
      this.add(new Buttons([button('Try again', () => this.load())]))
      this.focusFirst()
      retry(this, error, () => this.load())
      return
    }
    if (!current()) return
    startOver(this)
    if (!years.length) {
      put(this.scroll, this.heading, h('p', 'quiet', 'No watched movies or episodes with a play date yet.'))
      this.add(new Buttons([button('Back', close)]))
      this.focusFirst()
      return
    }
    put(this.scroll)
    this.years = this.add(new Years(years.map((year) => ({
      ...button(String(year.year), () => this.key('down'), () => this.selected === year),
      focused: () => { if (this.selected !== year) this.render(year) },
    })), 'years'))
    this.years.el.insertBefore(this.heading, this.years.el.firstChild)
    this.focusFirst()
  }
  render(year) {
    this.selected = year
    this.years.refresh()
    this.clearArt()
    // The year selector stays in place while the rows below it change.
    for (const row of this.lines.slice(1)) this.drop(row)
    if (this.summary) this.summary.remove()
    if (this.note) this.note.remove()
    const { movies, episodes, minutes, month, genre, shows, films } = year
    const covers = []
    for (let i = 0; i < 3; i++) {
      if (shows[i]) covers.push(shows[i].item)
      if (films[i]) covers.push(films[i])
    }
    this.pictures = covers.filter((x) => x.ImageTags && x.ImageTags.Primary).slice(0, 3).map((item) => picture(poster(item, 320), 320, item.Name))
    const stats = h('div', 'totals', count(movies, 'movie'), count(episodes, 'episode'), minutes > 0 ? h('div', 'quiet', runtime(minutes * 60) + ' combined runtime') : null)
    this.summary = h('div', 'summary',
      h('div', 'highlights', stats, h('div', 'posters', this.pictures)),
      h('div', 'facts', fact('Busiest month', month), genre && fact('Top genre', genre)),
      h('div', 'rankings', shows.length ? h('h2', '', 'Top shows') : null, films.length ? h('h2', '', 'Longest movies') : null))
    this.scroll.appendChild(arrive(this.summary))
    for (let i = 0; i < Math.max(shows.length, films.length); i++) {
      const entry = shows[i], film = films[i]
      const row = this.add(new Buttons([
        entry && rank(i + 1, entry.item, entry.count + ' ' + plural(entry.count, 'episode')),
        film && rank(i + 1, film, runtime(seconds(film))),
      ], 'rank'))
      if (!entry && shows.length) row.el.classList.add('second')
    }
    this.note = h('p', 'quiet', 'Each watched movie or episode counts once, in the year Jellyfin last recorded a play.')
    this.scroll.appendChild(this.note)
  }
}
