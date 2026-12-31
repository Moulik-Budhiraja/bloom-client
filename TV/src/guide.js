// Live TV. The guide keeps the times and the channel names in view while the remote moves between programs.
import { app, changed, close, open, top } from './app.js'
import * as art from './art.js'
import { showDetails } from './details.js'
import { show } from './pages.js'
import { play } from './player.js'
import { Buttons, button, Grid, h, Page, put, Row } from './ui.js'
import { isPlayed, progress } from './text.js'

const tabs = ['On now', 'Guide', 'Recordings', 'Scheduled']
const categories = [
  ['Playing now', { isAiring: true }],
  ['Movies', { isMovie: true }],
  ['Shows', { isSeries: true, isNews: false, isKids: false, isSports: false }],
  ['Sports', { isSports: true }],
  ['Kids', { isKids: true }],
  ['News', { isNews: true }],
]
const halfHour = 1800000, span = 6 * halfHour
const time = (at) => new Date(at).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' })
const date = (at) => new Date(at).toLocaleDateString([], { weekday: 'short', day: 'numeric', month: 'short' })
const join = (...parts) => parts.filter(Boolean).join(' · ')
const live = (x) => Date.parse(x.StartDate) <= Date.now() && Date.parse(x.EndDate) > Date.now()
const when = (x) => x.StartDate && join(date(x.StartDate), time(x.StartDate) + (x.EndDate ? ' to ' + time(x.EndDate) : ''))
const channel = (x) => ({ Id: x.ChannelId, Name: x.ChannelName || x.Name, Type: 'TvChannel' })
const channelName = (x) => join(x.Number || x.ChannelNumber, x.Name)
const details = (item) => open(new Program(item))
const timerPath = (series) => series ? '/LiveTv/SeriesTimers' : '/LiveTv/Timers'
const limited = (el) => {
  Object.assign(el.style, { whiteSpace: 'nowrap', overflow: 'hidden', textOverflow: 'ellipsis' })
  return el
}

// Jellyfin supplies the recording options, including the server's padding and retention settings.
class Program extends Page {
  constructor(item, series = false) {
    super('menu groups')
    this.item = item
    this.scroll.appendChild(limited(h('h1', '', item.Name)))
    this.scroll.appendChild(limited(h('p', 'quiet', join(item.EpisodeTitle, item.ChannelName, !series && when(item)))))
    this.status = h('p')
    Object.assign(this.status.style, { display: '-webkit-box', WebkitBoxOrient: 'vertical', WebkitLineClamp: '4', overflow: 'hidden' })
    const action = (label, run) => this.add(new Buttons([button(label, () => { if (!this.busy) run() })]))
    if (!series && live(item) && item.ChannelId) action('Watch', () => { close(); play(channel(item)) })
    const record = (all, id) => {
      const label = all ? (id ? 'Stop recording the series' : 'Record the series') : (id ? 'Don’t record' : 'Record')
      action(label, () => this.change(all, id))
    }
    if (!series && (item.TimerId || (item.Id && Date.parse(item.EndDate) > Date.now()))) record(false, item.TimerId)
    if (item.SeriesTimerId || (!series && item.IsSeries && item.Id)) record(true, item.SeriesTimerId)
    if (!series && item.Id) action('Details', async () => {
      if (this.full) {
        this.status.textContent = 'Loading…'
        await this.full
        if (top() !== this || this.busy) return
        this.status.textContent = this.item.Overview || ''
      }
      showDetails(this.item)
    })
    action('Back', close)
    this.scroll.appendChild(this.status)
    this.status.textContent = item.Overview || ''
    if (!series && item.Id && !item.Overview) this.full = app.client.item(item.Id).then((full) => {
      if (!full || this.busy || top() !== this) return
      this.item = Object.assign({}, item, full)
      this.status.textContent = full.Overview || ''
    }, () => {})
  }
  async change(series, id) {
    this.busy = true
    this.status.textContent = id ? 'Cancelling…' : 'Scheduling…'
    const { client } = app
    try {
      const path = timerPath(series)
      if (id) await client.send('DELETE', path + '/' + encodeURIComponent(id))
      else {
        const defaults = await client.get('/LiveTv/Timers/Defaults', { programId: this.item.Id })
        if (app.client !== client || top() !== this) return
        await client.post(path, defaults)
      }
      if (app.client === client) changed()
      if (top() === this) close()
    } catch (e) {
      this.busy = false
      this.status.textContent = id ? 'The server didn’t cancel that recording.' : 'The server couldn’t schedule that recording.'
    }
  }
}

/** Just the five channels on screen have cells, even when the guide has hundreds of channels. */
class Schedule {
  constructor() {
    this.el = h('div')
    this.list = []
    this.at = 0
    this.first = 0
  }
  get isReady() { return !!this.list.length }
  get x() { return 90 }
  set(channels, programs, start) {
    const selected = this.list[this.at]
    const byChannel = new Map()
    for (const p of programs) {
      const from = Math.max(start, Date.parse(p.StartDate)), to = Math.min(start + span, Date.parse(p.EndDate))
      if (!(from < to)) continue
      if (!byChannel.has(p.ChannelId)) byChannel.set(p.ChannelId, [])
      byChannel.get(p.ChannelId).push({ from, to, item: p })
    }
    this.channels = channels
    this.programs = byChannel
    this.start = start
    const row = Math.max(0, channels.findIndex((x) => selected && x.Id === selected.channel.Id))
    this.render(row, selected ? this.cursor : Math.max(start, Date.now()))
  }
  render(row, minute) {
    this.first = Math.max(0, Math.min(row, Math.max(this.first, row - 4), this.channels.length - 5))
    const times = h('div', 'quiet')
    Object.assign(times.style, { display: 'flex', margin: '20px 0 8px 300px', fontSize: '2.4rem' })
    for (let i = 0; i < 6; i++) times.appendChild(h('span', '', time(this.start + i * halfHour))).style.width = '240px'
    put(this.el, times)
    this.list = []
    for (let i = this.first; i < Math.min(this.first + 5, this.channels.length); i++) {
      const station = this.channels[i], line = this.el.appendChild(h('div'))
      Object.assign(line.style, { position: 'relative', height: '102px' })
      const cell = (item, left, width, minute, background = '') => {
        const name = item ? (item.TimerId ? '●  ' : '') + item.Name : channelName(station)
        const el = line.appendChild(limited(h('div', 'button', name)))
        Object.assign(el.style, { display: 'block', position: 'absolute', width: Math.max(4, width - 8) + 'px', left: left + 'px', height: '94px', lineHeight: '94px', borderRadius: '10px', padding: width < 50 ? '0' : '0 18px' })
        el.style.background = background
        this.list.push({ el, item, background, row: i, minute, channel: station })
      }
      cell(null, 0, 300, null)
      for (const { item, from, to } of this.programs.get(station.Id) || []) {
        const percent = 100 * (Date.now() - from) / (to - from)
        const shade = percent > 0 && percent < 100 ? `linear-gradient(to right,rgba(255,255,255,.17) ${percent}%,rgba(255,255,255,.08) ${percent}%)` : 'rgba(255,255,255,.06)'
        cell(item, 300 + 1440 * (from - this.start) / span, 1440 * (to - from) / span, (from + to) / 2, shade)
      }
    }
    this.caption = this.el.appendChild(h('div'))
    this.caption.style.marginTop = '14px'
    if (this.list.length) this.select(row, minute)
  }
  select(row, minute) {
    const candidates = this.list.filter((x) => x.row === row)
    const distance = (x) => Math.max(0, Date.parse(x.item.StartDate) - minute, minute - Date.parse(x.item.EndDate) + 1)
    const target = minute != null && candidates.length > 1 ? candidates.slice(1).reduce((a, b) => distance(a) <= distance(b) ? a : b) : candidates[0]
    this.at = this.list.indexOf(target)
    if (this.hasFocus) this.focus()
    // Carry the time across channels, even if one has no listings, or a much longer program.
    this.cursor = minute
  }
  focus() {
    this.blur()
    this.hasFocus = true
    const cell = this.selected = this.list[this.at], p = cell.item
    if (this.page.isPointed) this.cursor = cell.minute
    cell.el.style.background = ''
    cell.el.classList.add('f')
    put(this.caption, limited(h('h2', '', p ? join(p.Name, p.EpisodeTitle) : channelName(cell.channel))),
      limited(h('p', 'quiet', p ? join(channelName(cell.channel), when(p), p.TimerId && 'Scheduled') : (cell.channel.CurrentProgram || {}).Name)))
  }
  blur() {
    this.hasFocus = false
    if (!this.selected) return
    this.selected.el.style.background = this.selected.background
    this.selected.el.classList.remove('f')
    this.selected = null
    put(this.caption)
  }
  key(key) {
    const { item, channel, row } = this.list[this.at]
    if (key === 'ok') { if (item) details(item); else play(channel); return true }
    if (key === 'left' || key === 'right') {
      const to = this.at + (key === 'left' ? -1 : 1)
      if (this.list[to] && this.list[to].row === row) { this.at = to; this.cursor = this.list[to].minute; this.focus() }
      else this.page.adjacent(key === 'left' ? -1 : 1, row)
      return true
    }
    if (!['up', 'down'].includes(key)) return false
    const to = row + (key === 'up' ? -1 : 1)
    if (to < 0 || to >= this.channels.length) return false
    if (to < this.first || to >= this.first + 5) this.render(to, this.cursor)
    else this.select(to, this.cursor)
    return true
  }
}

class Guide extends Page {
  constructor(library, tab) {
    super()
    this.scroll.style.paddingTop = '48px'
    const name = limited(h('h1', '', library.Name))
    name.style.maxWidth = '530px'
    this.scroll.appendChild(h('div', 'head', name))
    this.tab = tab
    this.tabs = this.add(new Buttons(tabs.map((name) => button(name, () => this.choose(name), () => this.tab === name)), 'choices'))
    this.tabs.refresh()
    this.status = this.scroll.appendChild(h('p', 'quiet'))
    this.rows = new Map()
    this.day = 0
    this.client = app.client
    if (tab === 'Guide') this.dates()
  }
  choose(name) {
    if (name !== this.tab) {
      this.tab = name
      this.tabs.refresh()
      while (this.lines.length > 1) this.drop(this.lines[1])
      this.rows.clear()
      this.schedule = null
      if (name === 'Guide') this.dates()
    }
    this.shown()
  }
  adjacent(step, row) {
    const slot = this.slot + step, minute = this.start + (step > 0 ? span : -1)
    if (slot < 0 || slot >= this.times.list.length) {
      const day = this.day + step
      if (day < 0 || day >= this.days.list.length) return
      this.day = day
      this.days.refresh()
      this.slot = step > 0 ? 0 : Infinity
    } else this.slot = slot
    this.shown()
    this.pending = { row, minute }
  }
  dates() {
    this.days = this.add(new Buttons([]))
    this.times = this.add(new Buttons([]))
  }
  updateDays() {
    const today = new Date().toDateString()
    if (this.today === today && this.days.list.length) return
    this.today = today
    const days = Array.from({ length: 7 }, (_, day) => {
      const date = new Date()
      date.setDate(date.getDate() + day)
      const name = day ? date.toLocaleDateString([], { weekday: 'long' }) : 'Today'
      return button(name, () => { this.day = day; this.slot = day ? 6 : 0; this.days.refresh(); this.shown() }, () => this.day === day)
    })
    this.days.set(days)
    this.days.refresh()
  }
  timesForDay() {
    const midnight = new Date()
    midnight.setDate(midnight.getDate() + this.day)
    midnight.setHours(0, 0, 0, 0)
    const end = new Date(midnight)
    end.setDate(end.getDate() + 1)
    const start = this.day ? midnight.getTime() : Math.floor(Date.now() / halfHour) * halfHour
    const choices = []
    for (let at = start; at < end.getTime(); at += span) {
      const i = choices.length
      choices.push(button(!i && !this.day ? 'Now' : time(at), () => { this.slot = i; this.times.refresh(); this.shown() }, () => this.slot === i))
    }
    this.slot = Math.min(this.slot || 0, choices.length - 1)
    if (!this.times.hasFocus) this.times.at = this.slot
    this.times.set(choices)
    this.times.refresh()
    this.start = start + this.slot * span
  }
  hidden() { clearTimeout(this.later); this.request = null; this.pending = null }
  covered() { this.hidden() }
  back() { return this.line !== this.tabs && this.focus(this.tabs) }
  key(key) { this.pending = null; return super.key(key) }
  async shown() {
    this.hidden()
    if (document.hidden) return
    const { tab, client } = this
    const request = this.request = {}, current = () => this.request === request && app.client === client && top() === this
    if (tab === 'Guide') {
      this.updateDays()
      this.timesForDay()
      if (this.schedule && this.start !== this.schedule.start) {
        if (this.line === this.schedule) {
          this.pending = { row: this.schedule.selected.row, minute: this.schedule.cursor }
          this.focus(this.times)
        }
        this.drop(this.schedule)
        this.schedule = null
      }
    }
    this.say(this.rows.size || this.schedule ? '' : 'Loading…')
    try {
      if (tab === 'Guide') {
        const channels = await client.channels()
        if (!current()) return
        const programs = channels.length ? await client.post('/LiveTv/Programs', {
          channelIds: channels.map((x) => x.Id), userId: client.user, minEndDate: new Date(this.start).toISOString(),
          maxStartDate: new Date(this.start + span).toISOString(), sortBy: ['StartDate'], enableTotalRecordCount: false,
        }) : { Items: [] }
        if (!current()) return
        if (!this.schedule) this.schedule = this.add(new Schedule())
        this.schedule.set(channels, programs.Items, this.start)
        this.say(channels.length ? '' : 'There are no channels on this server.')
        if (!channels.length && this.line === this.schedule) this.focus(this.times)
        if (this.pending && this.line === this.times && channels.length) {
          this.schedule.render(Math.min(channels.length - 1, this.pending.row), this.pending.minute)
          this.focus(this.schedule)
        }
      } else if (tab === 'Recordings') {
        const list = await client.get('/LiveTv/Recordings', { userId: client.user, fields: 'PrimaryImageAspectRatio,Overview,DateCreated' })
        if (!current()) return
        const grid = this.rows.get(tab) || this.add(new Grid({
          shape: 'wide', open: show, hold: play,
          draw: (x) => ({ picture: art.wide(x, 640), title: x.Name, line: join(x.EpisodeTitle, x.Status === 'InProgress' ? 'Recording now' : (x.StartDate || x.DateCreated) && date(x.StartDate || x.DateCreated)), progress: progress(x), isPlayed: isPlayed(x) }),
        }))
        this.rows.set(tab, grid)
        const selected = grid.items[grid.at]
        if (selected) {
          const at = list.Items.findIndex((x) => x.Id === selected.Id)
          if (at >= 0) grid.at = at
        }
        grid.set(list.Items, list.Items.length)
        this.say(list.Items.length ? '' : 'Nothing has been recorded yet.')
        if (!list.Items.length) this.focus(this.tabs)
      } else if (tab === 'Scheduled') {
        await this.shelves(['Coming up', 'Series'].map((name, i) => [name, client.get(timerPath(i)).then(({ Items }) => i ? Items : Items.sort((a, b) => Date.parse(a.StartDate) - Date.parse(b.StartDate))), {
          open: (x) => open(new Program(Object.assign({}, x, i ? { SeriesTimerId: x.Id } : { Id: x.ProgramId, TimerId: x.Id }), !!i)),
          draw: (x) => ({ title: x.Name, line: i ? (x.RecordNewOnly ? 'New episodes' : 'Every episode') : when(x), text: x.ChannelName }),
          hasText: true,
        }]), 'Nothing is set to record.', current)
      } else {
        const rows = categories.map(([name, query]) => [name, client.get('/LiveTv/Programs', Object.assign({ userId: client.user, limit: 24, hasAired: query.isAiring ? null : false, fields: 'ChannelInfo,Overview,PrimaryImageAspectRatio' }, query)).then((x) => x.Items), {
          open: details,
          draw: (x) => ({ picture: art.wide(x, 640), title: x.Name, line: join(x.TimerId && '●', x.ChannelName, live(x) ? 'Until ' + time(x.EndDate) : when(x)) }),
        }])
        rows.splice(1, 0, ['Channels', client.channels(), { shape: 'square', open: play, draw: (x) => ({ picture: art.poster(x, 320), title: channelName(x), line: (x.CurrentProgram || {}).Name }) }])
        await this.shelves(rows, 'There are no channels on this server.', current)
      }
    } catch (error) {
      if (current()) this.say(error.message)
    }
    if (current()) {
      this.reveal(true)
      this.later = setTimeout(() => this.shown(), tab === 'Guide' || tab === 'On now' ? 60000 : 10000)
    }
  }
  say(words) {
    this.status.textContent = words
    this.places.clear()
  }
  async shelves(rows, empty, current) {
    let problem
    const answers = await Promise.all(rows.map(([, request]) => request.catch((e) => { problem = e; return null })))
    if (!current()) return
    rows.forEach(([title, , options], i) => {
      let row = this.rows.get(title)
      const items = answers[i]
      if (!items) return
      if (!items.length) { if (row) { this.drop(row); this.rows.delete(title) } return }
      if (row) row.set(items)
      else {
        const before = rows.slice(i + 1).map(([key]) => this.rows.get(key)).find(Boolean)
        row = this.add(new Row({ title, items, shape: 'wide', sleeps: true, ...options }), before)
        this.rows.set(title, row)
      }
    })
    this.say(problem ? problem.message : this.rows.size ? '' : empty)
    this.wakeNear()
  }
}

export const openGuide = (library, tab = 'Guide') => open(new Guide(library, tab))
