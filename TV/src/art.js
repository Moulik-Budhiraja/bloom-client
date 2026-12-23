// Finds the right picture for a title. Episodes and seasons often borrow their show's.
import { read, write } from './store.js'

let client = null
let found = {}
let waiting = []
let running = 0
let saving = 0

export function useClient(next) {
  client = next
  found = next ? read(`art ${next.base}`) || {} : {}
  waiting = []
}

const LOOKED_UP = ['Movie', 'Series', 'Season', 'Episode', 'BoxSet']
const OWN_STILL = ['Episode', 'Video', 'MusicVideo', 'Recording', 'Trailer', 'Program', 'CollectionFolder', 'Folder']
const isEmpty = (list) => !list || !Object.keys(list).length

/** Whether the server has nothing at all for a title that could be looked up. */
export function hasNoPicture(item) {
  return LOOKED_UP.includes(item.Type) && !item.ExtraType && isEmpty(item.ImageTags) && isEmpty(item.BackdropImageTags)
    && !item.SeriesPrimaryImageTag && !item.ParentPrimaryImageTag && isEmpty(item.ParentBackdropImageTags) && !item.ParentThumbImageTag
}

function primary(item, width) {
  if (item.ImageTags && item.ImageTags.Primary) return client.image(item.Id, 'Primary', item.ImageTags.Primary, width)
  if (item.ParentPrimaryImageItemId && item.ParentPrimaryImageTag) return client.image(item.ParentPrimaryImageItemId, 'Primary', item.ParentPrimaryImageTag, width)
  return null
}

/** Each of these gives an address, or what to look for: a list of [title, kind] with the best first. */
export function poster(item, width) {
  if (item.Type === 'Episode' && item.SeriesPrimaryImageTag) return client.image(item.SeriesId, 'Primary', item.SeriesPrimaryImageTag, width)
  const own = primary(item, width)
  if (own) return own
  if (item.SeriesId && item.SeriesPrimaryImageTag) return client.image(item.SeriesId, 'Primary', item.SeriesPrimaryImageTag, width)
  if (item.PrimaryImageTag) return client.image(item.Id, 'Primary', item.PrimaryImageTag, width)
  if (!hasNoPicture(item)) return null
  const wanted = item.Type === 'Episode' ? [] : [[item.Id, 'Primary']]
  if (item.SeriesId) wanted.push([item.SeriesId, 'Primary'])
  if (item.Type === 'Episode') wanted.push([item.Id, 'Primary'])
  return wanted
}

export function backdrop(item, width) {
  if (!isEmpty(item.BackdropImageTags)) return client.image(item.Id, 'Backdrop', item.BackdropImageTags[0], width, 0)
  if (item.ParentBackdropItemId && !isEmpty(item.ParentBackdropImageTags)) return client.image(item.ParentBackdropItemId, 'Backdrop', item.ParentBackdropImageTags[0], width, 0)
  return hasNoPicture(item) ? [[item.SeriesId || item.Id, 'Backdrop']] : null
}

export function wide(item, width) {
  const own = OWN_STILL.includes(item.Type) || !!item.ExtraType
  if (own && primary(item, width)) return primary(item, width)
  if (own && hasNoPicture(item)) return [[item.Id, 'Primary'], [item.SeriesId || item.Id, 'Backdrop']]
  const behind = backdrop(item, width)
  if (behind) return behind
  if (item.ImageTags && item.ImageTags.Thumb) return client.image(item.Id, 'Thumb', item.ImageTags.Thumb, width)
  if (item.ParentThumbItemId && item.ParentThumbImageTag) return client.image(item.ParentThumbItemId, 'Thumb', item.ParentThumbImageTag, width)
  return primary(item, width)
}

export function logo(item, width) {
  if (item.ImageTags && item.ImageTags.Logo) return client.image(item.Id, 'Logo', item.ImageTags.Logo, width)
  if (item.ParentLogoItemId && item.ParentLogoImageTag) return client.image(item.ParentLogoItemId, 'Logo', item.ParentLogoImageTag, width)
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

// Fetching pictures ahead of time

const ahead = []
const seen = new Set()
let fetching = 0

export function prefetch(url) {
  if (!url) return
  if (url.then) { url.then(prefetch); return }
  if (seen.has(url)) return
  if (seen.size > 600) seen.clear()
  seen.add(url)
  ahead.push(url)
  fetchNext()
}

function fetchNext() {
  if (fetching >= 3 || !ahead.length) return
  fetching++
  const image = new Image()
  image.onload = image.onerror = () => { fetching--; fetchNext() }
  image.src = ahead.pop()
}
