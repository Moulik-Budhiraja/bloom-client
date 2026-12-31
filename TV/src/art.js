// Finds the right picture for a title. Episodes and seasons often borrow their show's.
import { read, write } from './store.js'

let client = null
let found = {}
let waiting = []
let running = 0
let saving = 0

export function useClient(next) {
  clearTimeout(saving)
  client = next
  found = next ? read(`art ${next.base}`) || {} : {}
  waiting = []
  later.length = 0
}

const LOOKED_UP = ['Movie', 'Series', 'Season', 'Episode', 'BoxSet']
const OWN_STILL = ['Episode', 'Video', 'MusicVideo', 'Recording', 'Trailer', 'Program', 'CollectionFolder', 'Folder']
const isEmpty = (list) => !list || !Object.keys(list).length

/** Whether the server has nothing at all for a title that could be looked up. */
export function hasNoPicture(item) {
  return LOOKED_UP.includes(item.Type) && !item.ExtraType && isEmpty(item.ImageTags) && isEmpty(item.BackdropImageTags)
    && !item.SeriesPrimaryImageTag && !item.ParentPrimaryImageTag && isEmpty(item.ParentBackdropImageTags) && !item.ParentThumbImageTag
}

const hashes = new Map()
/** What a picture roughly looks like, by its address, if the server has said so. */
export const hashOf = (url) => (typeof url === 'string' && hashes.get(url)) || null
/** The address of a picture that came with an item, which may be its show's. */
function image(item, id, kind, tag, width, index) {
  const url = client.image(id, kind, tag, width, index), known = item.ImageBlurHashes && item.ImageBlurHashes[kind === 'Sign' ? 'Primary' : kind], hash = known && known[tag]
  // A channel's sign can be see-through, and would have the blur around it.
  if (hash && kind !== 'Sign') { if (hashes.size > 4000) hashes.clear(); hashes.set(url, hash) }
  return url
}

function primary(item, width) {
  if (item.ImageTags && item.ImageTags.Primary) return image(item, item.Id, item.Type === 'TvChannel' ? 'Sign' : 'Primary', item.ImageTags.Primary, width)
  if (item.ParentPrimaryImageItemId && item.ParentPrimaryImageTag) return image(item, item.ParentPrimaryImageItemId, 'Primary', item.ParentPrimaryImageTag, width)
  return null
}

/** Each of these gives an address, or what to look for: a list of [title, kind] with the best first. */
export function poster(item, width) {
  if (item.Seerr) {
    const path = item.Seerr.posterPath || item.Seerr.profilePath
    return path ? 'https://image.tmdb.org/t/p/w500' + path : null
  }
  if (item.Type === 'Episode' && item.SeriesPrimaryImageTag) return image(item, item.SeriesId, 'Primary', item.SeriesPrimaryImageTag, width)
  const own = primary(item, width)
  if (own) return own
  if (item.SeriesId && item.SeriesPrimaryImageTag) return image(item, item.SeriesId, 'Primary', item.SeriesPrimaryImageTag, width)
  if (item.PrimaryImageTag) return image(item, item.Id, 'Primary', item.PrimaryImageTag, width)
  if (!hasNoPicture(item)) return null
  const wanted = item.Type === 'Episode' ? [] : [[item.Id, 'Primary']]
  if (item.SeriesId) wanted.push([item.SeriesId, 'Primary'])
  if (item.Type === 'Episode') wanted.push([item.Id, 'Primary'])
  return wanted
}

export function backdrop(item, width) {
  if (item.Seerr) return item.Seerr.backdropPath ? 'https://image.tmdb.org/t/p/w1280' + item.Seerr.backdropPath : null
  if (!isEmpty(item.BackdropImageTags)) return image(item, item.Id, 'Backdrop', item.BackdropImageTags[0], width, 0)
  if (item.ParentBackdropItemId && !isEmpty(item.ParentBackdropImageTags)) return image(item, item.ParentBackdropItemId, 'Backdrop', item.ParentBackdropImageTags[0], width, 0)
  return hasNoPicture(item) ? [[item.SeriesId || item.Id, 'Backdrop']] : null
}

export function wide(item, width) {
  const own = OWN_STILL.includes(item.Type) || !!item.ExtraType
  if (own && primary(item, width)) return primary(item, width)
  if (own && hasNoPicture(item)) return [[item.Id, 'Primary'], [item.SeriesId || item.Id, 'Backdrop']]
  const behind = backdrop(item, width)
  if (behind) return behind
  if (item.ImageTags && item.ImageTags.Thumb) return image(item, item.Id, 'Thumb', item.ImageTags.Thumb, width)
  if (item.ParentThumbItemId && item.ParentThumbImageTag) return image(item, item.ParentThumbItemId, 'Thumb', item.ParentThumbImageTag, width)
  return primary(item, width)
}

export function logo(item, width) {
  if (item.Seerr) return null
  if (item.ImageTags && item.ImageTags.Logo) return image(item, item.Id, 'Logo', item.ImageTags.Logo, width)
  if (item.ParentLogoItemId && item.ParentLogoImageTag) return image(item, item.ParentLogoItemId, 'Logo', item.ParentLogoImageTag, width)
  return hasNoPicture(item) ? [[item.SeriesId || item.Id, 'Logo']] : null
}

/** Posters and logos with the title on them, and backdrops without. The server lists the best rated first. */
export function best(list) {
  const result = {}
  for (const [kind, isTitled] of [['Primary', true], ['Backdrop', false], ['Logo', true]]) {
    const choices = list.filter((x) => x.Type === kind && x.Url)
    const one = choices.find((x) => !!x.Language === isTitled) || choices[0]
    if (one) result[kind] = one.Url
  }
  return result
}

/** TheMovieDb keeps each picture in a few sizes, and the originals are far bigger than a TV shows. */
export function sized(url, width) {
  if (!url.includes('image.tmdb.org/t/p/original/') || url.endsWith('.svg')) return url
  const size = width > 1280 ? 'w1920_and_h1080_bestv2' : `w${[342, 500, 780, 1280].find((w) => w >= width * 0.8)}`
  return url.replace('/t/p/original/', `/t/p/${size}/`)
}

/** The address of a picture, now if it's known, or once the server has looked. `first` goes ahead of what's waiting. */
export function find(wanted, width, first = true) {
  if (!wanted || typeof wanted === 'string') return wanted
  const next = (i) => {
    if (i >= wanted.length) return null
    const [id, kind] = wanted[i], known = found[id]
    if (known) return known[kind] ? sized(known[kind], width) : next(i + 1)
    return lookUp(id, first).then(() => (found[id] ? next(i) : null))
  }
  return next(0)
}

function lookUp(id, first) {
  let job = waiting.find((x) => x.id === id)
  if (!job) {
    job = { id, client }
    job.done = new Promise((resolve) => { job.finish = resolve })
    if (first) waiting.unshift(job); else waiting.push(job)
  } else if (first && !job.isRunning) {
    waiting.splice(waiting.indexOf(job), 1)
    waiting.unshift(job)
  }
  pump()
  return job.done
}

function pump() {
  while (running < 5) {
    const job = waiting.find((x) => !x.isRunning)
    if (!job) return
    job.isRunning = true
    running++
    job.client.remoteImages(job.id).then((list) => {
      if (job.client !== client) return
      found[job.id] = best(list)
      clearTimeout(saving)
      saving = setTimeout(() => write(`art ${client.base}`, found), 1500)
    }, () => {}).then(() => {
      running--
      const place = waiting.indexOf(job)
      if (place >= 0) waiting.splice(place, 1)
      job.finish()
      pump()
    })
  }
}

// Loading pictures. The server may have to make them first, and it takes far longer over many at once.
// So a few load at a time: what's on the pages first, then what may be needed next, then the rest of the libraries.

const TOGETHER = 10
const wanted = [], ahead = [], later = []
const seen = new Set(), loaded = new Set()
const pauses = new Set()
let loading = 0, fetching = 0, making = false, isBusy = () => false
/** Asking for a picture takes the TV a moment, so there's none of that while a page opens or a button is held. Until then there are the blurs. */
export function pause(why, is) { if (is) pauses.add(why); else if (pauses.delete(why) && !pauses.size) next() }

/** Loads a picture into `image`. What it returns gives up on it, for a card that has left the screen. `isSeen` says whether it would be on it. */
export function load(image, url, done, failed, isSeen = () => true) {
  const job = { image, url, isSeen }
  const end = (then) => () => { if (job.isOver) return; job.isOver = true; if (job.isRunning) loading--; then(); next() }
  image.onload = end(() => { remember(url); done() })
  image.onerror = end(failed)
  // One that was here before comes from the TV itself.
  if (!pauses.size && loaded.has(url)) { image.src = url; if (image.complete && image.naturalWidth) image.onload(); return () => {} }
  wanted.push(job)
  next()
  return () => {
    if (job.isOver) return
    job.isOver = true
    if (job.isRunning) { loading--; image.src = '' } else wanted.splice(wanted.indexOf(job), 1)
    next()
  }
}
function remember(url) { if (loaded.size > 3000) loaded.clear(); loaded.add(url) }

function next() {
  if (pauses.size) return
  while (loading < TOGETHER && wanted.length) {
    // What's on the screen goes first. The rows above it are still drawn, and after a held button they were here before it.
    const job = wanted.splice(Math.max(0, wanted.findIndex((x) => x.isSeen())), 1)[0]
    job.isRunning = true
    loading++
    job.image.src = job.url
  }
  fetchNext()
}

/** Whether a card still waits for its picture. */
export const isLoading = () => loading > 0 || wanted.length > 0

export function prefetch(url) {
  if (!url) return
  if (url.then) { url.then(prefetch); return }
  if (seen.has(url)) return
  if (seen.size > 3000) seen.clear()
  seen.add(url)
  ahead.push(url)
  // What was wanted long ago hardly matters anymore.
  if (ahead.length > 80) seen.delete(ahead.shift())
  fetchNext()
}

function fetchNext() {
  if (pauses.size || loading || fetching >= 3) return
  if (!ahead.length) return makeNext()
  const picture = new Image(), url = ahead.pop()
  fetching++
  picture.onload = () => { fetching--; remember(url); fetchNext() }
  picture.onerror = () => { fetching--; fetchNext() }
  picture.src = url
}

/** Has the server make pictures before anyone asks for them, one at a time and only while nothing else happens. It keeps them, so this is done once. */
export function make(urls, done) {
  urls.forEach((url) => { if (typeof url === 'string' && url.startsWith(client.base)) later.push({ url, client }) })
  if (done) later.push({ done, client })
  makeNext()
}
/** `busy` says whether the TV has something better to do. */
export function waitWhile(busy) { isBusy = busy }

function makeNext() {
  if (making || !later.length) return
  making = true
  const again = (wait) => setTimeout(() => { making = false; makeNext() }, wait)
  if (loading || fetching || ahead.length || isBusy()) return again(1000)
  const job = later.shift()
  if (job.client !== client) return again(0)
  if (job.done) { job.done(); return again(0) }
  // Only the head, so that the TV doesn't have to take in what it doesn't show yet.
  fetch(job.url, { method: 'HEAD' }).then(() => again(0), () => again(5000))
}
