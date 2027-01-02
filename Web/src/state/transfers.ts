import { bytes, left } from '../api/format'
import { companion, seesAll, requestPath, requests, seerrGet, seerrUser, type Episode, type SeerrMedia, type SeerrRequest } from './seerr'

export const stages = {
  queued: 'Queued', downloading: 'Downloading', paused: 'Paused', stalled: 'Stalled', checking: 'Checking files',
  downloaded: 'Waiting to import', importing: 'Importing', blocked: 'Needs attention', scanning: 'Scanning library', ready: 'In your library',
}
export interface Transfer {
  mediaType: string
  tmdbId: number
  id: string
  stage: keyof typeof stages
  size: number
  left: number
  speed?: number
  eta?: number
  quality?: string
  episodes?: Episode[]
  priority?: boolean
}
export interface Wish {
  path: string
  orders: SeerrRequest[]
  parts: Transfer[]
}

export const canPrioritize = (part: Transfer) => typeof part.priority === 'boolean' && /^[a-f0-9]{32}$/.test(part.id) && ['queued', 'downloading', 'stalled'].includes(part.stage)
export async function prioritize(part: Transfer) {
  if (!canPrioritize(part) || !seesAll(seerrUser.peek())) throw Error('You can’t change this download’s priority.')
  await companion('/' + part.id + '/priority/' + (part.priority ? 0 : 1), 'PUT')
}

export function measurements(part: Transfer) {
  const active = part.stage === 'downloading' || part.stage === 'importing'
  const valid = part.size > 0 && part.size < 1e19 && part.left >= 0 && part.left <= part.size
  const partial = ['queued', 'blocked'].includes(part.stage) && part.left > 0 && part.left < part.size
  const stopped = ['paused', 'stalled', 'blocked'].includes(part.stage)
  const share = valid && (active || partial || stopped && part.stage !== 'blocked') ? 1 - part.left / part.size : null
  const track = ['scanning', 'checking'].includes(part.stage) ? null : part.stage === 'ready' ? 1 : active ? share : (share ?? 0)
  const rate = active && part.speed != null && part.speed >= 0 && part.speed < 1e15 ? (part.speed === 0 ? '0 KB' : bytes(Math.round(part.speed))) + '/s' : ''
  const eta = active && part.speed !== 0 && part.eta && part.eta > 0 && part.eta < 8640000 ? left(part.eta) : ''
  const amount = share != null ? Math.floor((part.size - part.left) * 100 / part.size) + '% · ' + bytes(part.size - part.left) + ' of ' + bytes(part.size)
    : part.stage === 'queued' && valid ? bytes(part.size) : ''
  return { stopped, track, amount, rate: [rate, eta].filter(Boolean).join(' · ') }
}

/** A season arriving as one file is repeated for every episode. Its byte count belongs to the whole season. */
function fallback(media: SeerrMedia): Transfer[] {
  const grouped = new Map<string, Transfer>()
  for (const [index, file] of (media.downloadStatus ?? []).entries()) {
    const id = file.downloadId || String(index), state = file.status?.toLowerCase() ?? ''
    let part = grouped.get(id)
    if (!part) {
      const stage = ['completed', 'importpending', 'importing', 'imported'].includes(state) ? 'importing'
        : ['queued', 'delay'].includes(state) ? 'queued' : state === 'paused' ? 'paused'
        : ['warning', 'failed', 'downloadclientunavailable'].includes(state) ? 'stalled'
        : !file.size ? 'queued' : file.sizeLeft === 0 ? 'importing' : 'downloading'
      const eta = file.estimatedCompletionTime ? (Date.parse(file.estimatedCompletionTime) - Date.now()) / 1000 : undefined
      part = { id, mediaType: media.mediaType!, tmdbId: media.tmdbId!, stage, eta, size: stage === 'importing' ? 0 : file.size, left: file.sizeLeft, episodes: [] }
      grouped.set(id, part)
    }
    if (file.episode && !part.episodes!.some((one) => one.seasonNumber === file.episode!.seasonNumber && one.episodeNumber === file.episode!.episodeNumber)) part.episodes!.push(file.episode)
  }
  return [...grouped.values()]
}

const path = (one: Pick<SeerrMedia, 'mediaType' | 'tmdbId'>) => requestPath({ id: 0, status: 0, media: one })
export function groupDownloads(orders: SeerrRequest[], live: SeerrMedia[], transfers: Transfer[], unrestricted = false) {
  const table = new Map<string, Wish>(), media = new Map<string, SeerrMedia>()
  function wish(key: string) {
    if (!table.has(key)) table.set(key, { path: key, orders: [], parts: [] })
    return table.get(key)!
  }
  for (const order of orders) {
    const key = requestPath(order)
    if (key && order.status !== 3) {
      wish(key).orders.push(order)
      if ((unrestricted || order.status === 2) && order.media?.downloadStatus?.length) media.set(key, order.media)
    }
  }
  for (const one of live) {
    const key = path(one)
    if (!key) continue
    if (one.downloadStatus?.length) media.set(key, one)
    else if (!table.has(key)) wish(key).orders.push({ id: 0, status: one.status === 2 ? 1 : 2, media: one })
  }
  const seen = new Set<string>()
  for (const part of transfers) {
    const key = path(part)
    if (!key || !part.id || !Object.hasOwn(stages, part.stage) || seen.has(part.id)) continue
    seen.add(part.id)
    wish(key).parts.push(part)
  }
  for (const [key, one] of media) {
    const row = wish(key)
    if (row.parts.length) continue
    const seasons = new Set(row.orders.filter((order) => order.status === 2).flatMap((order) => order.seasons?.map((season) => season.seasonNumber) ?? []))
    row.parts = fallback(one).filter((part) => unrestricted || !key.startsWith('/tv/') || part.episodes?.length && part.episodes.every((episode) => seasons.has(episode.seasonNumber)))
  }
  const active: Wish[] = [], queued: Wish[] = [], waiting: Wish[] = [], added: string[] = []
  const rank = (part: Transfer) => part.priority ? 0 : ['downloading', 'importing'].includes(part.stage) ? 1 : part.stage === 'queued' ? 3 : 2
  for (const row of table.values()) {
    const parts = row.parts.filter((one) => one.stage !== 'ready').sort((a, b) => rank(a) - rank(b))
    const ready = row.parts.length > 0 && !parts.length
    const orders = row.orders.filter((one) => one.status === 1 || one.status === 4 || one.status === 2 && one.media?.status !== 5 && (!ready || row.path.startsWith('/tv/')))
    if (parts.length) {
      const group = parts.every((one) => one.stage === 'queued') ? queued : active
      group.push({ ...row, orders, parts })
    } else {
      if (ready || row.orders.some((one) => one.status === 5 || one.media?.status === 5)) added.push(row.path)
      if (orders.length) waiting.push({ ...row, orders, parts })
    }
  }
  queued.sort((a, b) => Number(!!b.parts[0]?.priority) - Number(!!a.parts[0]?.priority))
  const attention = (one: Wish) => one.orders.some((r) => r.status === 1) ? 0 : one.orders.some((r) => r.status === 4) ? 1 : 2
  waiting.sort((a, b) => attention(a) - attention(b))
  return { active, queued, waiting, added }
}

export async function serverDownloads() {
  const live = async (filter: string, take: number) => seesAll(seerrUser.peek()) ? (await seerrGet<{results: SeerrMedia[]}>('/media', { filter, take, sort: 'modified' })).results : []
  const [orders, coming, pending] = await Promise.all([requests(true), live('processing', 300).catch(() => []), live('pending', 100).catch(() => [])])
  return { orders, live: [...coming, ...pending] }
}
