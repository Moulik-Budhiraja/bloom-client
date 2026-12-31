// IndexedDB stores blobs out of line. A download and a seek never need the whole file in JS memory.
import { place } from './text.js'

const blockSize = 4 * 1024 * 1024
const key = (entry) => [entry.owner, entry.item.Id]
const blocksFor = (entry) => IDBKeyRange.bound(key(entry), key(entry).concat(Infinity))
const unavailable = 'This TV can’t store downloads.'
let db
async function transaction(write, work) {
  if (!db) db = new Promise((resolve, reject) => {
    const request = indexedDB.open('BloomDownloads', 1)
    request.onupgradeneeded = () => {
      request.result.createObjectStore('titles')
      request.result.createObjectStore('parts')
    }
    request.onerror = () => reject(Error(unavailable))
    request.onsuccess = () => resolve(request.result)
  })
  const store = await db
  return new Promise((resolve, reject) => {
    const tx = store.transaction(['titles', 'parts'], write ? 'readwrite' : 'readonly')
    tx.onabort = () => reject(tx.error || Error(unavailable))
    tx.oncomplete = () => resolve(answer && answer.result)
    let answer
    try { answer = work(tx.objectStore('titles'), tx.objectStore('parts')) } catch (e) { tx.abort(); reject(e) }
  })
}

export const entries = (owner) => transaction(false, (titles) => titles.getAll(IDBKeyRange.bound([owner], [owner, []])))
export const discard = (entry) => transaction(true, (titles, parts) => {
  parts.delete(blocksFor(entry))
  titles.delete(key(entry))
})
export async function savedFile(entry) {
  const parts = await transaction(false, (_, files) => files.getAll(blocksFor(entry)))
  const blob = new Blob(parts, { type: entry.mime })
  if (!entry.size || blob.size !== entry.size) throw Error('Part of this download is missing. Remove it and try again.')
  return blob
}
export const savePosition = (entry, position) => updateEntry(entry, { position })
export const pause = (entry) => updateEntry(entry, { paused: true })
function updateEntry(entry, changes) {
  Object.assign(entry, changes)
  // Audio can keep playing after someone removes the download, or even saves a new copy.
  return transaction(true, (titles) => {
    const current = titles.get(key(entry))
    current.onsuccess = () => {
      const saved = current.result
      if (saved && saved.created === entry.created) titles.put(Object.assign(saved, changes), key(entry))
    }
  })
}

// Keep just what the controls use. The full reply can include authenticated stream URLs.
function pick(value, names) {
  const copy = {}
  for (const name of names.split(' ')) if (value[name] != null) copy[name] = value[name]
  return copy
}
function info(full, source) {
  const item = pick(full, 'Id Name Type SeriesName IndexNumber ParentIndexNumber RunTimeTicks Album AlbumArtist Artists')
  if (full.UserData) item.UserData = pick(full.UserData, 'PlayedPercentage Played')
  item.Chapters = (full.Chapters || []).map((x) => pick(x, 'Name StartPositionTicks'))
  const file = pick(source, 'Id Container Size Bitrate')
  file.MediaStreams = (source.MediaStreams || []).filter((x) => !x.IsExternal && ['Audio', 'Video'].includes(x.Type))
    .map((x) => pick(x, 'Index Type Codec Width Height VideoRangeType Channels Language BitRate'))
  item.MediaSources = [file]
  return item
}
const audio = (item) => item.Type === 'Audio' || item.Type === 'AudioBook'
const formats = {
  mp4: 'video/mp4', m4v: 'video/mp4', mov: 'video/quicktime', mkv: 'video/x-matroska', webm: 'video/webm',
  mp3: 'audio/mpeg', m4a: 'audio/mp4', m4b: 'audio/mp4', ogg: 'audio/ogg', opus: 'audio/ogg', wav: 'audio/wav', flac: 'audio/flac', aac: 'audio/aac',
}
const denied = 'This account can’t download this title.'
const unsupported = 'This TV can’t play this file offline.'
const interrupted = 'Download interrupted. Resume to try again.'
const noSpace = 'There’s not enough space on this TV.'
const other = 'This file changed. Remove the download and start again.'

export class Download {
  constructor(owner, client, item) {
    this.owner = owner
    this.client = client
    this.item = item
    this.abort = window.AbortController && new AbortController()
  }
  cancel() {
    this.cancelled = true
    if (this.abort) this.abort.abort()
    if (this.reader) this.reader.cancel().catch(() => {})
    if (this.stopChecking) this.stopChecking()
  }
  check() { if (this.cancelled) throw Error('Paused') }
  async save(previous, update, ready = () => true) {
    const { client, item, owner } = this
    const [full, me] = await Promise.all([client.item(item.Id), client.me()])
    this.check()
    if (!full || full.Id !== item.Id || full.CanDownload === false || !me || !me.Policy || !me.Policy.EnableContentDownloading) throw Error(denied)
    const sources = full.MediaSources || [], source = sources.find((x) => x.Id === full.Id) || sources[0] || full
    const format = (source.Container || full.Container || (full.Path || '').split('.').pop()).split(',')[0].toLowerCase()
    const book = full.Type === 'Book'
    if (book && !/^(pdf|epub|cbz|zip|cbr|rar|cb7|7z|cbt|tar)$/.test(format)) throw Error('This TV can’t read this book.')
    const mime = book ? 'application/octet-stream' : format === 'mp4' && audio(full) ? 'audio/mp4' : formats[format]
    if (!mime || source.IsInfiniteStream || (!book && !document.createElement('video').canPlayType(mime))) throw Error(unsupported)
    const entry = this.entry = previous || { owner, item: info(full, source), mime, position: place(full), size: source.Size || 0, received: 0, created: Date.now() }
    const tag = source.ETag || full.ETag || full.Etag || ''
    if (previous && (entry.owner !== owner || entry.item.Id !== item.Id || entry.mime !== mime || entry.tag !== tag || (source.Size && entry.size && source.Size !== entry.size))) throw Error(other)
    entry.tag = tag
    entry.paused = false
    const storage = navigator.storage
    const free = storage && storage.estimate ? await storage.estimate().catch(() => null) : null
    const checkSpace = () => { if (free && entry.size - entry.received > free.quota - free.usage) throw Error(noSpace) }
    checkSpace()
    this.check()
    if (!entry.size || entry.received < entry.size) await this.receive(entry, update, checkSpace)
    this.check()
    // A second decoder would take the picture away from the movie that's on.
    while (!book && !ready()) {
      this.check()
      if (!this.waiting) { this.waiting = true; update(entry) }
      await new Promise((resolve) => setTimeout(resolve, 1000))
    }
    this.check()
    try { if (!book) await this.verify(await savedFile(entry)) } catch (error) {
      if (!this.cancelled) await discard(entry)
      throw error
    }
    this.check()
    const complete = Object.assign({}, entry, { complete: true })
    await transaction(true, (titles) => titles.put(complete, key(entry)))
    update(complete)
    return complete
  }
  async receive(entry, update, checkSpace) {
    const { client, item } = this
    const headers = { Authorization: client.authorization }
    // Without a revision to compare, a partial copy could belong to an older file.
    if (entry.received && entry.tag) headers.Range = 'bytes=' + entry.received + '-'
    const timer = () => setTimeout(() => { this.timedOut = true; this.cancel() }, 60000)
    let waiting = timer()
    try {
      const response = await fetch(client.url('/Items/' + encodeURIComponent(item.Id) + '/Download'), {
        headers, signal: this.abort ? this.abort.signal : undefined, cache: 'no-store',
      })
      clearTimeout(waiting)
      if (response.status === 401 || response.status === 403) throw Error(denied)
      if (![200, 206].includes(response.status) || !response.body) throw Error(interrupted)
      this.reader = response.body.getReader()
      this.check()
      const range = response.headers.get('Content-Range')
      const length = Number(response.headers.get('Content-Length'))
      if (response.status === 206) {
        const parts = /^bytes (\d+)-(\d+)\/(\d+)$/.exec(range || '')
        if (!headers.Range || (range && (!parts || +parts[1] !== entry.received || +parts[2] + 1 !== +parts[3]))) throw Error(other)
        if (!range && !(length && entry.size === entry.received + length)) throw Error(interrupted)
      } else if (entry.received) {
        await discard(entry)
        entry.received = 0
      }
      if (length && entry.size && length + entry.received !== entry.size) throw Error(other)
      if (!entry.size && length) entry.size = length + entry.received
      checkSpace()
      this.check()
      const first = entry.received, start = Date.now()
      const save = async (blob) => {
        const offset = entry.received
        const next = Object.assign({}, entry, { received: offset + blob.size })
        if (next.size && next.received > next.size) throw Error(other)
        // If the TV exits or runs out of space, only the committed bytes count.
        await transaction(true, (titles, files) => {
          if (blob.size) files.put(blob, key(entry).concat(offset))
          titles.put(next, key(entry))
        })
        entry.received = next.received
        update(entry, (entry.received - first) * 1000 / Math.max(1, Date.now() - start))
      }
      let chunks = [], bytes = 0
      await save(new Blob())
      for (;;) {
        this.check()
        waiting = timer()
        const { done, value } = await this.reader.read()
        clearTimeout(waiting)
        this.check()
        if (done) break
        chunks.push(value)
        bytes += value.byteLength
        if (bytes >= blockSize) { await save(new Blob(chunks)); bytes = 0; chunks = [] }
      }
      if (bytes) await save(new Blob(chunks))
      if (!entry.received || (entry.size && entry.received !== entry.size)) throw Error(interrupted)
      if (!entry.size) entry.size = entry.received
    } catch (e) {
      if (this.timedOut || e.name === 'TypeError') throw Error(interrupted)
      if (e.name === 'QuotaExceededError') throw Error(noSpace)
      throw e
    } finally {
      clearTimeout(waiting)
      if (this.reader) this.reader.cancel().catch(() => {})
    }
  }
  /** A decoder can accept the container but reject its tracks. Check a frame before saying it's ready. */
  verify(file) {
    this.check()
    return new Promise((resolve, reject) => {
      const video = document.createElement('video'), url = URL.createObjectURL(file)
      const finish = (ok) => {
        this.stopChecking = null
        clearTimeout(timeout)
        video.onloadeddata = video.onerror = null
        video.removeAttribute('src')
        video.load()
        URL.revokeObjectURL(url)
        if (ok) resolve(); else reject(Error(unsupported))
      }
      this.stopChecking = () => finish(false)
      const timeout = setTimeout(this.stopChecking, 20000)
      video.preload = 'auto'
      video.onloadeddata = () => finish(audio(this.item) || video.videoWidth > 0)
      video.onerror = () => finish(false)
      video.src = url
      video.load()
    })
  }
}
