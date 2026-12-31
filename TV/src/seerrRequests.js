// Requests and their progress. Menus keep their selection as downloads change.
import { app, close, open, top } from './app.js'
import { Buttons, button, Page, h } from './ui.js'
import { openOffline } from './offline.js'
import { connected, connectSeerr, enabled, isConnected, issue, listed, pathFor, sameUser, seerrGet, toggleSeerr } from './seerrClient.js'
import { tasteRequests } from './tasteData.js'
import { showSeerr } from './seerr.js'

export class Choices extends Page {
  constructor(title) {
    super('menu groups')
    this.client = app.client
    this.scroll.appendChild(h('h1', '', title))
    this.words = this.scroll.appendChild(h('p', 'quiet', 'Loading…'))
  }
  get current() { return top() === this && app.client === this.client }
  draw(text, list) {
    const selected = this.line && this.line.choice
    this.at = -1
    while (this.lines.length) this.drop(this.lines[this.lines.length - 1])
    this.words.textContent = text || ' '
    for (const [name, run, id = name] of list.filter(Boolean)) {
      const line = this.add(new Buttons([button(h('span', '', name), () => { if (!this.busy) run() })]))
      line.choice = id
    }
    if (this.lines.length) this.focus(this.lines.find((x) => x.choice === selected) || this.lines[0])
  }
  async perform(work, done, note = 'Sending…') {
    if (!this.current || this.busy) return
    this.busy = true
    this.words.textContent = note
    try {
      const value = await work()
      if (this.current) done(value)
    } catch (e) {
      if (this.current) this.words.textContent = e.message
    } finally { this.busy = false }
  }
}

class RequestsSettings extends Choices {
  constructor() { super('Requests') }
  async shown() {
    await connectSeerr()
    if (!this.current) return
    const user = connected()
    this.draw(user ? 'Signed in to Seerr as ' + (user.displayName || app.account.userName) : issue(), [
      user && ['Downloads', openDownloads],
      !user && [enabled() ? 'Try again' : 'Turn on', () => this.perform(() => toggleSeerr(true), () => this.shown(), 'Connecting…')],
      enabled() && ['Turn off on this TV', () => this.perform(() => toggleSeerr(false), () => this.shown())],
      ['Back', close],
    ])
  }
}
export const seerrSettings = () => open(new RequestsSettings())

const manages = (user) => !!(user.permissions & (2 | 16))
export const allowed = (user, isShow) => user && !!(user.permissions & (2 | 16 | 32 | (isShow ? 524288 : 262144)))

export function choicesFor(details, user) {
  const media = details.mediaInfo || {}, states = new Map()
  for (const season of media.seasons || []) states.set(season.seasonNumber, Math.max(season.status, states.get(season.seasonNumber) || 0))
  const requests = media.requests || []
  return (details.seasons || []).filter((s) => s.seasonNumber > 0 || (user.enableSpecialEpisodes && s.seasonNumber === 0))
    .map((s) => {
      const number = s.seasonNumber, status = states.get(number)
      const asked = requests.filter((r) => (r.seasons || []).some((x) => x.seasonNumber === number))
      const state = status === 5 ? 'Available' : [2, 3].includes(status) || asked.some((x) => [1, 2].includes(x.status)) ? 'Requested' : asked.some((x) => x.status === 4) ? 'Failed' : null
      return { number, name: s.name || (number ? 'Season ' + number : 'Specials'), state }
    }).sort((a, b) => a.number - b.number)
}

class Order extends Choices {
  constructor(item) { super(item.Name); this.item = item }
  async shown() {
    const path = pathFor(this.item)
    this.draw('Checking availability…', [['Back', close, 'waiting']])
    try {
      if (!path) throw Error('No TMDB number for this title.')
      const details = await seerrGet(path)
      if (!this.current) return
      const user = connected(), series = this.item.Type === 'Series', media = details.mediaInfo || {}
      if (!allowed(user, series)) throw Error('Your account can’t request this title.')
      if (details.id !== Number(this.item.ProviderIds.Tmdb)) throw Error('Seerr returned a different title.')
      if (!series) {
        if ([2, 3, 4, 5].includes(media.status)) return this.draw(media.status >= 4 ? 'Already available' : 'Already requested', [['Downloads', openDownloads], ['Back', close]])
        return this.draw('Request this movie?', [['Request', () => this.send()], ['Back', close]])
      }
      if (media.status === 5) return this.draw('All seasons are available.', [['Back', close]])
      this.seasons = choicesFor(details, user)
      this.available = this.seasons.filter((s) => !s.state).map((s) => s.number)
      const first = this.available.find((n) => n > 0)
      this.whole = user.partialRequestsEnabled === false
      this.chosen = new Set(this.whole ? this.available : first ? [first] : [])
      this.choose()
    } catch (e) { if (this.current) this.draw(e.message, [['Requests settings', seerrSettings], ['Back', close]]) }
  }
  choose() {
    const { chosen, available } = this, all = chosen.size === available.length
    const options = this.seasons.map(({ number, name, state }) => {
      const pick = () => { if (chosen.has(number)) chosen.delete(number); else chosen.add(number); this.choose() }
      const text = state || (chosen.has(number) ? 'Selected' : '')
      return [[name, text].filter(Boolean).join(' · '), state || this.whole ? () => { this.words.textContent = state || 'This server only accepts whole shows.' } : pick, number]
    })
    const send = () => { if (chosen.size) this.send(Array.from(chosen).sort((a, b) => a - b)); else this.words.textContent = 'Choose at least one season.' }
    this.draw(available.length ? 'Choose seasons' : 'No seasons left to request', [
      available.length && ['Request ' + chosen.size + (chosen.size === 1 ? ' season' : ' seasons'), send, 'send'],
      available.length > 1 && !this.whole && [all ? 'Clear selection' : 'Select all', () => { this.chosen = new Set(all ? [] : available); this.choose() }, 'all'],
      ...options, ['Back', close],
    ])
  }
  send(seasons) {
    const mediaType = this.item.Type === 'Series' ? 'tv' : 'movie', mediaId = Number(this.item.ProviderIds.Tmdb)
    this.perform(async () => {
      const answer = await seerrGet('/request', null, 'POST', { mediaType, mediaId, is4k: false, seasons })
      if (!answer.media || answer.media.tmdbId !== mediaId || (answer.type || answer.media.mediaType) !== mediaType || ![1, 2, 3, 4, 5].includes(answer.status)) throw Error('Check Downloads to see if the request went through.')
      if (answer.status === 3) throw Error('Seerr declined the request.')
      if (answer.status === 4) throw Error('The request failed.')
      return answer
    }, (answer) => {
      this.shown = () => {}
      this.draw(answer.status === 1 ? 'Waiting for approval' : 'Requested', [['Done', close], ['Downloads', openDownloads]])
    })
  }
}
export const requestSeerr = (item) => open(new Order(item))

const percent = (done, size) => Math.min(100, Math.max(0, Math.round(done / size * 100))) + '%'
const eta = (at) => {
  const remaining = Math.ceil((new Date(at).getTime() - Date.now()) / 60000)
  return remaining > 60 ? Math.floor(remaining / 60) + ' hr ' + remaining % 60 + ' min left' : remaining > 0 ? remaining + ' min left' : ''
}
export function progress(request) {
  const media = request.media || {}, parts = new Set()
  let size = 0, done = 0, until = 0
  for (const file of media.downloadStatus || []) {
    if (!(file.size > 0) || !(file.sizeLeft >= 0) || (file.downloadId && parts.has(file.downloadId))) continue
    if (file.downloadId) parts.add(file.downloadId)
    size += file.size
    done += file.size - file.sizeLeft
    until = Math.max(until, Date.parse(file.estimatedCompletionTime) || 0)
  }
  if (size) return [percent(done, size), until && eta(until)].filter(Boolean).join(' · ')
  return { 1: 'Waiting for approval', 3: 'Declined', 4: 'Failed', 5: 'Available' }[request.status] || (media.status === 5 ? 'Available' : media.serviceId == null ? 'Waiting for a download' : 'Looking for a file')
}

class RequestInfo extends Choices {
  constructor(info) { super(info.item.Name); this.info = info }
  hidden() { clearTimeout(this.timer); this.generation = null }
  async refresh(generation) {
    if (!this.current || this.busy || generation !== this.generation) return
    const latest = await requests(true).catch(() => null)
    if (!this.current || this.busy || generation !== this.generation) return
    const update = latest && latest.find((x) => x.id === this.info.request.id)
    if (update) this.info.request = update
    this.shown()
  }
  shown() {
    this.hidden()
    const { request, item } = this.info, user = connected()
    if (!user) return this.draw(issue(), [['Back', close]])
    if ([1, 2].includes(request.status)) {
      const generation = this.generation = {}
      this.timer = setTimeout(() => this.refresh(generation), 10000)
    }
    const staff = Number.isSafeInteger(request.id) && manages(user), own = request.requestedBy && request.requestedBy.id === user.id
    const update = (action) => () => this.perform(() => seerrGet('/request/' + request.id + (action ? '/' + action : ''), null, action ? 'POST' : 'DELETE'), close)
    const confirm = () => {
      this.hidden()
      this.draw('Cancel this request?', [['Keep request', () => this.shown()], ['Cancel request', update(), 'confirm']])
    }
    const downloads = (request.media.downloadStatus || []).map((file, i) => {
      const part = file.episode
      const label = part ? 'S' + part.seasonNumber + ' E' + part.episodeNumber : file.title || 'File ' + (i + 1)
      const words = [label, file.size && file.sizeLeft >= 0 ? percent(file.size - file.sizeLeft, file.size) : file.status, eta(file.estimatedCompletionTime)].filter(Boolean).join(' · ')
      return [words, () => { this.words.textContent = words }]
    })
    this.draw(progress(request), [
      ['Details', () => showSeerr(item)],
      staff && request.status === 1 && ['Approve', update('approve')],
      staff && request.status === 1 && ['Decline', update('decline')],
      staff && request.status === 4 && ['Retry', update('retry')],
      (staff || own) && request.status === 1 && ['Cancel request', confirm],
      ...downloads, ['Back', close],
    ])
  }
}

export async function requests(withDownloads = false) {
  const { client } = app
  if (!(await connectSeerr()) || app.client !== client) return []
  const before = connected()
  if (!before) return []
  const get = async (filter) => (await seerrGet('/request', { take: filter === 'available' ? 20 : 100, skip: 0, sort: filter === 'available' ? 'modified' : 'added', filter })).results
  const live = async (filter, take) => (await seerrGet('/media', { filter, take, sort: 'modified' })).results || []
  const [open, failed, available, coming, pending] = await Promise.all([
    get('unavailable'), get('failed').catch(() => []), get('available').catch(() => []),
    withDownloads ? live('processing', 300).catch(() => []) : [],
    withDownloads ? live('pending', 100).catch(() => []) : [],
  ])
  const user = connected()
  if (client !== app.client || !sameUser(before, user)) return []
  const all = open.concat(failed, available).filter((x) => x.media && x.media.tmdbId && (manages(user) || x.requestedBy && x.requestedBy.id === user.id))
  const unique = Array.from(new Map(all.map((r) => [r.id, r])).values())
  tasteRequests(unique.filter((r) => r.requestedBy && r.requestedBy.id === user.id))
  for (const media of coming.concat(pending)) {
    if (!media.tmdbId || !media.id) continue
    const related = unique.filter((r) => r.media.id === media.id)
    for (const request of related) if (media.downloadStatus && media.downloadStatus.length) request.media = media
    if (!related.length && manages(user)) unique.push({ id: 'media/' + media.id, media, status: media.status === 2 ? 1 : 2 })
  }
  return unique
}

class Downloads extends Choices {
  constructor() { super('Downloads'); this.names = new Map() }
  hidden() { clearTimeout(this.timer); this.generation = null }
  async shown() {
    clearTimeout(this.timer)
    const generation = this.generation = {}, current = () => this.current && this.generation === generation
    const rows = [window.indexedDB && ['On this TV', openOffline]]
    if (!this.loaded) this.draw('Checking requests…', rows)
    try {
      if (!(await connectSeerr())) throw Error(issue())
      if (!current()) return
      const list = await requests(true)
      if (!current()) return
      this.loaded = true
      const byId = (r) => '/' + (r.type || r.media.mediaType) + '/' + r.media.tmdbId
      const draw = (finished = false) => {
        const lines = list.map((request) => {
          const path = byId(request), item = this.names.get(path), numbers = (request.seasons || []).map((x) => x.seasonNumber)
          if (!item) return finished ? ['Couldn’t load title · ' + progress(request), () => this.shown(), request.id] : null
          const name = [item.Name, numbers.length ? 'S' + numbers.join(', ') : '', progress(request)].filter(Boolean).join(' · ')
          return [name, () => open(new RequestInfo({ item, request })), request.id]
        }).filter(Boolean)
        const status = !list.length ? 'No requests yet' : lines.length === list.length ? '' : 'Loading requests…'
        this.draw(status, rows.concat(lines, [['Refresh', () => this.shown()], ['Requests settings', seerrSettings]]))
      }
      draw()
      const missing = Array.from(new Set(list.map(byId))).filter((path) => !this.names.has(path))
      const load = async () => {
        while (missing.length && current()) {
          const path = missing.shift()
          try {
            const item = listed(await seerrGet(path), path.split('/')[1])
            if (item) this.names.set(path, item)
          } catch { /* Keep the rest available. */ }
          if (current() && !(missing.length % 5)) draw()
        }
      }
      await Promise.all([load(), load(), load()])
      if (current()) draw(true)
    } catch (e) {
      if (current()) this.draw(e.message, rows.concat([['Requests settings', seerrSettings], ['Back', close]]))
    }
    if (current() && isConnected()) this.timer = setTimeout(() => this.shown(), 10000)
  }
}
export const openDownloads = () => open(new Downloads())
