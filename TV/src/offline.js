// Files saved on this TV, separate for each Jellyfin server and user.
import { app, close, open, top, trouble } from './app.js'
import { Buttons, button, h, Menu, Page } from './ui.js'
import { listen } from './listen.js'
import { view } from './viewer.js'
import { discard, Download, entries, pause, savedFile, savePosition } from './offlineStore.js'
import { play } from './player.js'
import { code, clock } from './text.js'
import { prefs } from './preferences.js'

const running = new Map()
const ownerOf = ({ server, user, base }) => JSON.stringify([server || base, user])

/** Resume interrupted transfers after a restart, a network change or standby. A pause from the remote sticks. */
export async function resumeDownloads() {
  const { account, client } = app
  if (!account || !client || document.hidden) return
  const owner = ownerOf(account)
  let list
  try {
    if (!window.indexedDB) return
    list = await entries(owner)
  } catch (e) { return }
  if (app.client !== client || document.hidden) return
  for (const entry of list) {
    if (!entry.complete && !entry.paused && !running.has(entry.item.Id)) begin(owner, entry.item, entry)
  }
  const page = top()
  if (page instanceof Downloads && page.owner === owner) page.shown()
}
window.addEventListener('online', resumeDownloads)

export function stopDownloads() {
  for (const job of running.values()) job.cancel()
  running.clear()
}

/** A show sends the episode that's about to play. Channels and listings don't have a file. */
export function downloadAction(item) {
  if (!item || item.Seerr || item.CanDownload === false || item.LocationType === 'Virtual' || !['Movie', 'Episode', 'Video', 'MusicVideo', 'Audio', 'AudioBook', 'Recording', 'Book'].includes(item.Type)) return null
  try { if (!window.indexedDB || !URL.createObjectURL || !window.ReadableStream) return null } catch (e) { return null }
  return ['Download', () => openOffline(item)]
}

export function openOffline(item) { return open(new Downloads(item)) }

const size = (bytes) => bytes >= 1e9 ? (bytes / 1e9).toFixed(2) + ' GB' : bytes >= 1e6 ? (bytes / 1e6).toFixed(1) + ' MB' : Math.ceil(bytes / 1e3) + ' KB'
const name = (item) => [item.SeriesName || item.AlbumArtist, item.Type === 'Episode' && code(item), item.Name].filter(Boolean).join(' · ')

function status(entry, job) {
  if (entry.complete) return size(entry.size)
  if (job && job.waiting) return 'Waiting for playback to finish'
  if (job && !job.entry) return 'Starting…'
  if (job && entry.size && entry.received === entry.size) return 'Checking…'
  const amount = entry.size ? Math.floor(entry.received / entry.size * 100) + '% of ' + size(entry.size) : size(entry.received)
  return [amount, !job ? 'Paused' : job.rate ? size(job.rate) + '/s' : ''].filter(Boolean).join(' · ')
}

function refresh(job, error) {
  if (running.get(job.item.Id) !== job) return
  if (job.done) running.delete(job.item.Id)
  const page = top()
  if (!(page instanceof Downloads) || page.owner !== job.owner) return
  if (error && (!job.cancelled || job.timedOut)) page.problem = error.message
  if (job.done) page.shown()
  else if (job.entry) page.update(job.entry, job)
}

function begin(owner, item, previous) {
  const job = new Download(owner, app.client, item)
  running.set(item.Id, job)
  const finish = async (error) => {
    if (job.paused && job.entry) {
      try { await pause(job.entry) } catch (e) { job.cancelled = false; error = Error('Couldn’t save the pause.') }
    }
    job.done = true
    refresh(job, error)
  }
  job.save(previous, (entry, rate) => {
    job.entry = entry
    job.rate = rate
    refresh(job)
  }, () => !app.player && !app.listener && !document.hidden).then(() => finish(), finish)
}

class Downloads extends Page {
  constructor(item) {
    super('menu groups elsewhere')
    this.client = app.client
    this.owner = ownerOf(app.account)
    this.wanted = item
    this.scroll.appendChild(h('h1', '', 'On this TV'))
    this.status = this.scroll.appendChild(h('p', 'quiet', 'Loading…'))
  }
  get current() { return this.client === app.client && top() === this }
  hidden() { this.round = null }
  async shown() {
    const round = this.round = {}
    try {
      const list = await entries(this.owner)
      if (!this.current || this.round !== round) return
      const wanted = this.wanted
      this.wanted = null
      if (wanted && !running.has(wanted.Id) && !list.some((x) => x.item.Id === wanted.Id)) begin(this.owner, wanted)
      for (const job of running.values()) {
        if (job.owner !== this.owner) continue
        const at = list.findIndex((x) => x.item.Id === job.item.Id)
        if (at < 0) list.push(job.entry || { item: job.item, created: Date.now() })
        else if (job.entry) list[at] = job.entry
      }
      this.draw(list.sort((a, b) => b.created - a.created), wanted && wanted.Id)
    } catch (e) {
      if (this.current && this.round === round) { this.problem = 'This TV can’t store downloads.'; this.draw([]) }
    }
  }
  draw(list, selected) {
    const id = selected || (this.line && this.line.id)
    this.at = -1
    while (this.lines.length) this.drop(this.lines[this.lines.length - 1])
    this.status.textContent = this.problem || (list.length ? '' : 'No downloads yet')
    for (const entry of list) {
      const item = entry.item, job = running.get(item.Id)
      const label = h('span', '', name(item))
      label.style.maxWidth = '820px'
      const note = h('span', '', status(entry, job))
      note.style.marginLeft = '28px'
      const action = (title, run) => button(title, () => { if (this.current && !this.busy) run() })
      const primary = job ? 'Pause' : !entry.complete ? 'Resume download' : item.Type === 'Book' ? 'Read' : entry.position ? 'Resume ' + clock(entry.position) : 'Play'
      const line = this.add(new Buttons([
        action([label, note], () => {
          this.problem = ''
          if (job) { job.paused = true; job.cancel() }
          else if (!entry.complete) { begin(this.owner, item, entry); this.draw(list) }
          else this.start(entry, Math.max(0, entry.position - prefs.resumeRewind))
        }),
        entry.complete && entry.position > 0 && item.Type !== 'Book' && action('From start', () => this.start(entry, 0)),
        !job && action('Remove', () => this.remove(entry)),
      ]))
      line.id = item.Id
      line.note = note
      line.list[0].el.appendChild(h('span', '', ' · ' + primary))
    }
    if (!list.length) this.add(new Buttons([button('Back', close)]))
    this.focus(this.lines.find((x) => x.id === id) || this.lines[0])
  }
  update(entry, job) {
    const line = this.lines.find((x) => x.id === entry.item.Id)
    if (line) line.note.textContent = status(entry, job)
  }
  remove(entry) {
    open(new Menu('Remove download?', name(entry.item), [
      ['Cancel', () => {}],
      ['Remove from this TV', async () => {
        this.problem = ''
        try { await discard(entry) } catch (e) { this.problem = 'Couldn’t remove the download.' }
        if (this.current) this.shown()
      }],
    ], close))
  }
  async start(entry, from) {
    this.busy = true
    try {
      const blob = await savedFile(entry)
      if (!this.current || app.player) return
      if (entry.item.Type === 'Book') return view(entry.item, { offline: blob })
      const url = URL.createObjectURL(blob)
      const onProgress = (time, ended) => savePosition(entry, ended ? 0 : time).catch(() => { this.problem = 'Couldn’t save your place.' })
      const start = entry.mime.startsWith('audio/') ? listen : play
      const release = () => URL.revokeObjectURL(url)
      try { start(entry.item, { local: true, trailers: 0, from, offline: { url, onProgress, release } }) } catch (e) { release(); throw e }
    } catch (e) {
      if (this.current) open(trouble(e.message, [button('Back', close)]))
    } finally { this.busy = false }
  }
}
