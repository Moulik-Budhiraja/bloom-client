// The relay signs in to Seerr with Jellyfin Quick Connect. A refusal by the relay isn't a Jellyfin sign-out.
import { computed, signal } from '@preact/signals'
import { ServerError, withQuery, type Client, type Query } from '../api/client'
import { distinct, listed, pathFor, pathOf, type SeerrMedia, type SeerrRequest, type SeerrTitle, type SeerrUser } from '../api/listing'
import type { Item } from '../api/types'
import { alternatives, client, verifyAddress } from './accounts'
import { sameId } from './remote'
import { read, write } from './storage'

export * from '../api/listing'

const absent = 'Requests need Seerr on your Bloom web server.'
const changed = () => Error('The account changed.')
interface Connection {
  owner: Client
  base: string
  user?: SeerrUser
  job?: Promise<boolean>
  retryAt?: number
  recent?: { until: number; value: Promise<SeerrRequest[]> }
  sending: Set<string>
  revision: number
  addresses: string
}
let active: Connection | undefined
const signedIn = signal<{ owner: Client; user: SeerrUser } | null>(null)
export const seerrUser = computed(() => signedIn.value?.owner === client.value ? signedIn.value?.user ?? null : null)
export const seerrAddress = computed(() => {
  const user = seerrUser.value
  if (!user || !active) return ''
  return user.applicationUrl || 'Connected via ' + (active.base || location.origin)
})
export const seerrIssue = signal('')
const optOut = (owner: Client) => 'requestsOff/' + owner.accountKey
const preference = signal(0)
export const requestsEnabled = computed(() => { preference.value; return !!client.value && !read(optOut(client.value)) })
export const latestRequest = signal(0)
const orders = signal<SeerrRequest[]>([])
export function ordersFor(item: Item) {
  const path = pathFor(item)
  return seerrUser.value && path ? orders.value.filter((order) => requestPath(order) === path) : []
}
const marks = signal(new Map<string, string>())
const addresses = (owner: Client) => JSON.stringify(alternatives(owner))
const current = (state: Connection) => state === active && state.owner === client.peek() && state.addresses === addresses(state.owner)
const check = (state: Connection) => { if (!current(state)) throw changed() }

async function send<T>(state: Connection, base: string, path: string, query?: Query, method = 'GET', body?: unknown, signal?: AbortSignal): Promise<T> {
  check(state)
  const headers: Record<string, string> = { Authorization: state.owner.authorization, Accept: 'application/json' }
  if (body) headers['Content-Type'] = 'application/json'
  if (signal?.aborted) throw new DOMException('Cancelled', 'AbortError')
  const controller = new AbortController(), abort = () => controller.abort(), timer = setTimeout(abort, 25000)
  signal?.addEventListener('abort', abort)
  try {
    const response = await fetch(withQuery(base + '/bloom/seerr' + path, query ?? {}), {
      method, headers, credentials: 'omit', redirect: 'error', cache: 'no-store', signal: controller.signal, body: body ? JSON.stringify(body) : undefined,
    })
    const value = await response.json().catch(() => null)
    check(state)
    if (!response.ok || !value || typeof value !== 'object') throw Object.assign(Error(value?.message || absent), { status: response.status })
    return value
  } finally { clearTimeout(timer); signal?.removeEventListener('abort', abort) }
}

async function discover(state: Connection): Promise<boolean> {
  let message = absent
  for (const base of [state.owner.base, ...alternatives(state.owner)]) {
    try {
      if (base !== state.owner.base) await verifyAddress(state.owner, base)
      const user = await send<SeerrUser>(state, base, '/connect', undefined, 'POST')
      if (!user.id || !sameId(user.jellyfinUserId, state.owner.userId)) throw Error('Seerr signed in as another user.')
      check(state)
      state.base = base
      state.user = user
      state.retryAt = undefined
      signedIn.value = { owner: state.owner, user }
      seerrIssue.value = ''
      return true
    } catch (error) {
      if (!current(state)) return false
      if ((error as { status?: number }).status !== 404) message = (error as Error).message || absent
    }
  }
  if (current(state)) { state.retryAt = Date.now() + 60000; signedIn.value = null; seerrIssue.value = message }
  return false
}

export async function connectSeerr(again = false): Promise<boolean> {
  const owner = client.peek()
  if (!active || !current(active) || !requestsEnabled.peek()) {
    active = undefined
    signedIn.value = null
    marks.value = new Map()
    orders.value = []
    seerrIssue.value = ''
  }
  if (!owner?.token) return false
  if (!requestsEnabled.peek()) { seerrIssue.value = 'Requests are off in this browser.'; return false }
  if (active) {
    if (active.user) return true
    if (active.job && (!active.retryAt || !again && active.retryAt > Date.now())) return active.job
  }
  const state: Connection = { owner, base: owner.base, sending: new Set(), revision: 0, addresses: addresses(owner) }
  active = state
  seerrIssue.value = ''
  return state.job = discover(state)
}

export function toggleSeerr(on: boolean) {
  const owner = client.peek()
  if (owner) {
    if (!on && active?.user && current(active)) send(active, active.base, '/disconnect', undefined, 'POST').catch(() => {})
    write(optOut(owner), !on || null)
    preference.value++
  }
  return connectSeerr(true)
}

export async function seerrGet<T>(path: string, query?: Query, method = 'GET', body?: unknown, signal?: AbortSignal): Promise<T> {
  const owner = client.peek()
  if (!await connectSeerr() || owner !== client.peek() || !active?.user) throw Error(seerrIssue.peek() || absent)
  const state = active, { job, user } = state
  try { return await send<T>(state, state.base, path, query, method, body, signal) } catch (error) {
    if ((error as { status?: number }).status !== 401 || !current(state)) throw error
    // Share one reconnection across concurrent reads. Never repeat a write.
    if (job === state.job) {
      state.user = undefined
      state.job = discover(state)
    }
    if (method !== 'GET' || !await state.job || !current(state) || state.user?.id !== user?.id) throw error
    return send<T>(state, state.base, path, query, method, undefined, signal)
  }
}

export async function titles(path: string, query?: Query, signal?: AbortSignal): Promise<Item[]> {
  const { results } = await seerrGet<{ results: SeerrTitle[] }>(path, query, 'GET', undefined, signal)
  return distinct(results.map((one) => listed(one, /^\/(discover\/)?tv\//.test(path + '/') ? 'tv' : 'movie')))
}
export const searchSeerr = (term: string, page = 1, signal?: AbortSignal) => term ? titles('/search', { query: term, page }, signal) : Promise.resolve([])
export const similarSeerr = (item: Item, page = 1) => pathFor(item) && item.Type !== 'Person' ? titles(pathFor(item) + '/recommendations', { page }).catch(() => []) : Promise.resolve([])
export async function knownFor(item: Item) {
  if (!pathFor(item) || item.Type !== 'Person') return []
  const found = await seerrGet<NonNullable<SeerrTitle['credits']>>(pathFor(item) + '/combined_credits')
  const cast = (found.cast ?? []).filter((one) => !one.genreIds?.some((id) => [10767, 10763, 10764].includes(id)) && !/^(self|himself|herself|themselves)/i.test(one.character ?? ''))
  const crew = (found.crew ?? []).filter((one) => ['Director', 'Writer', 'Screenplay', 'Creator', 'Novel'].includes(one.job ?? ''))
  return distinct([...cast, ...crew].filter((one) => one.posterPath).sort((a, b) => (b.voteCount ?? 0) - (a.voteCount ?? 0)).map((one) => listed(one)))
}

export async function getListing(id: string) {
  const path = pathOf(id), [, kind, number] = path.split('/')
  const info = await seerrGet<SeerrTitle>(path)
  const item = listed(info, kind)
  if (!item || info.id !== Number(number) || pathFor(item) !== path) throw Error('Seerr returned a different title.')
  return item
}
export async function details(item: Item): Promise<SeerrTitle> {
  const path = pathFor(item)
  if (!path) throw Error('This title has no TMDB number.')
  const info = await seerrGet<SeerrTitle>(path)
  if (info.id !== Number(path.split('/')[2]) || (info.mediaType && info.mediaType !== path.split('/')[1])) throw Error('Seerr returned a different title.')
  return info
}

export async function copyInLibrary(item: Item): Promise<Item | null> {
  const owner = client.peek(), path = pathFor(item)
  if (!owner || !path || item.Type === 'Person') return null
  const { Items } = await owner.items({
    recursive: true, includeItemTypes: item.Type, anyProviderIdEquals: 'Tmdb.' + path.split('/')[2], fields: 'ProviderIds',
    limit: 8, collapseBoxSetItems: false, excludeLocationTypes: 'Virtual',
  })
  if (client.peek() !== owner) throw changed()
  const copy = Items.find((one) => pathFor(one) === path && one.LocationType !== 'Virtual')
  if (copy) return copy
  const id = item.Seerr?.mediaInfo?.jellyfinMediaId
  if (!id || !/^[a-f\d-]{32,36}$/i.test(id)) return null
  const found = await owner.item(id).catch((error) => {
    if (error instanceof ServerError && error.status === 404) return null
    throw error
  })
  if (client.peek() !== owner) throw changed()
  return found && found.Type === item.Type && found.LocationType !== 'Virtual' && (!pathFor(found) || pathFor(found) === path) ? found : null
}

export const manages = (user: SeerrUser | null) => !!((user?.permissions ?? 0) & (2 | 16))
export const seesAll = (user: SeerrUser | null) => manages(user) && user?.seesAll === true
export const canRequest = (user: SeerrUser | null, show: boolean) => !!((user?.permissions ?? 0) & (2 | 16 | 32 | (show ? 524288 : 262144)))
export function choicesFor(details: SeerrTitle, user: SeerrUser) {
  const media = details.mediaInfo ?? {}, states = new Map<number, number>()
  for (const season of media.seasons ?? []) states.set(season.seasonNumber, Math.max(season.status ?? 0, states.get(season.seasonNumber) ?? 0))
  const unique = new Map(details.seasons?.map((one) => [one.seasonNumber, one]))
  return [...unique.values()].filter((one) => Number.isSafeInteger(one.seasonNumber) && (one.seasonNumber > 0 || user.enableSpecialEpisodes && one.seasonNumber === 0)).map((one) => {
    const number = one.seasonNumber, status = states.get(number)
    const asked = (media.requests ?? []).filter((r) => r.seasons?.some((season) => season.seasonNumber === number))
    const state = status === 5 ? 'In your library' : status === 2 || status === 3 || asked.some((r) => [1, 2].includes(r.status)) ? 'Requested' : asked.some((r) => r.status === 4) ? 'Failed' : null
    return { number, name: one.name || (number ? 'Season ' + number : 'Specials'), episodes: one.episodeCount ?? 0, state }
  }).sort((a, b) => a.number - b.number)
}

const statusOf = (media?: SeerrMedia, request?: SeerrRequest) => {
  if (request?.status === 3) return '+'
  if (request?.status === 1) return 'Pending'
  if (request?.status === 4) return 'Failed'
  if (request?.status === 5 || media?.status === 5) return 'Available'
  if (media?.status === 2) return 'Pending'
  if (media?.status === 3 || request?.status === 2) {
    let done = 0, total = 0
    const seen = new Set<string>()
    for (const file of media?.downloadStatus ?? []) {
      if (file.downloadId && seen.has(file.downloadId) || !(file.size > 0 && file.sizeLeft >= 0 && file.sizeLeft <= file.size)) continue
      if (file.downloadId) seen.add(file.downloadId)
      total += file.size
      done += file.size - file.sizeLeft
    }
    return total ? Math.floor(100 * done / total) + '%' : 'Requested'
  }
  return media?.status === 4 ? 'Available' : '+'
}
export function markFor(item: Item): string {
  if (!item.Seerr || item.Type === 'Person') return ''
  return (seerrUser.value && marks.value.get(pathFor(item))) || statusOf(item.Seerr.mediaInfo)
}

export function requestPath(request: SeerrRequest) {
  const kind = request.type || request.media?.mediaType, number = request.media?.tmdbId
  return (kind === 'movie' || kind === 'tv') && number && Number.isSafeInteger(number) && number > 0 ? `/${kind}/${number}` : ''
}
// A season still arriving or awaiting approval should not disappear behind an earlier one that's ready.
const priority = (mark?: string) => !mark ? -1 : mark.endsWith('%') ? 5 : mark === 'Failed' ? 4 : mark === 'Pending' ? 3 : mark === 'Requested' ? 2 : mark === 'Available' ? 1 : 0
async function readRequests(state: Connection, user: SeerrUser, revision: number) {
  const get = async (filter: string) => (await seerrGet<{results: SeerrRequest[]}>('/request', { take: filter === 'available' ? 20 : 100, skip: 0, sort: filter === 'available' ? 'modified' : 'added', filter })).results
  const [open, failed, available] = await Promise.all([get('unavailable'), get('failed').catch(() => []), get('available').catch(() => [])])
  check(state)
  const rows = new Map<number, SeerrRequest>(), next = new Map<string, string>()
  for (const one of [...open, ...failed, ...available]) {
    const path = requestPath(one)
    if (!path || rows.has(one.id) || !seesAll(user) && one.requestedBy?.id !== user.id) continue
    rows.set(one.id, one)
    const mark = statusOf(one.media, one)
    if (priority(mark) > priority(next.get(path))) next.set(path, mark)
  }
  if (state.revision === revision) {
    marks.value = next
    orders.value = [...rows.values()]
  }
  return [...rows.values()]
}
export async function requests(force = false): Promise<SeerrRequest[]> {
  const owner = client.peek()
  if (!await connectSeerr() || owner !== client.peek() || !active?.user) return []
  const state = active
  if (!force && state.recent && state.recent.until > Date.now()) return state.recent.value
  const value = readRequests(state, active.user, ++state.revision)
  state.recent = { until: Date.now() + 30000, value }
  try { return await value } catch (error) { if (state.recent?.value === value) state.recent = undefined; throw error }
}

function remember(state: Connection, path: string, value: string) {
  check(state)
  state.recent = undefined
  state.revision++
  marks.value = new Map(marks.peek()).set(path, value)
  latestRequest.value++
}

const standardOnly = (media: SeerrMedia) => (media.status4k == null || media.status4k === 1) && !media.downloadStatus4k?.length
export function canAskAgain(item: Item, user: SeerrUser | null) {
  const media = item.Seerr?.mediaInfo
  return seesAll(user) && !!media?.id && (media.status === 4 || media.status === 5) && standardOnly(media) &&
    !media.downloadStatus?.length && !media.requests?.some((one) => [1, 2].includes(one.status)) &&
    !media.seasons?.some((one) => !standardOnly(one) || one.status === 2 || one.status === 3)
}

export async function requestTitle(item: Item, seasons?: number[], again = false) {
  const state = active, path = pathFor(item), isShow = item.Type === 'Series', mediaType = isShow ? 'tv' : 'movie'
  if (!state?.user || !current(state) || !item.Seerr || !path || item.Type === 'Person' || !canRequest(state.user, isShow)) throw Error('Your account can’t request this title.')
  if (state.sending.has(path)) throw Error('Already sending this request.')
  if (again && !canAskAgain(item, state.user)) throw Error('Check the library before requesting this title again.')
  if (isShow) {
    const available = choicesFor(again ? { ...item.Seerr, mediaInfo: undefined } : item.Seerr, state.user).filter((one) => !one.state).map((one) => one.number)
    if (!seasons?.length || new Set(seasons).size !== seasons.length || seasons.some((n) => !available.includes(n)) || state.user.partialRequestsEnabled === false && available.some((n) => !seasons.includes(n))) throw Error('Check the seasons you selected.')
  } else if (!again && markFor(item) !== '+') throw Error('Already requested.')
  state.sending.add(path)
  try {
    const mediaId = Number(path.split('/')[2])
    const target = again ? '/request/again' : '/request'
    const confirmation = again ? { confirm: true, recordId: item.Seerr.mediaInfo!.id } : {}
    const response = await seerrGet<SeerrRequest>(target, undefined, 'POST', { mediaType, mediaId, is4k: false, seasons: isShow ? seasons : undefined, ...confirmation })
    if (!response.id || requestPath(response) !== path || ![1, 2, 3, 4, 5].includes(response.status)) throw Error('Check Server downloads to see if the request went through.')
    if (response.status === 3) throw Error('The request was declined.')
    check(state)
    orders.value = [response, ...orders.peek().filter((one) => one.id !== response.id)]
    remember(state, path, statusOf(response.media, response))
    if (response.status === 4) throw Error('The request failed.')
    return response
  } finally { state.sending.delete(path) }
}

export type Decision = 'approve' | 'decline' | 'retry' | 'cancel' | 'stop'
export function decisions(request: SeerrRequest, user: SeerrUser | null): Decision[] {
  if (!user || !Number.isSafeInteger(request.id) || request.id < 1 || !requestPath(request)) return []
  if (manages(user)) {
    if (request.status === 1) return ['approve', 'decline', 'cancel']
    if (request.status === 2 && request.media?.status !== 5) {
      const media = request.media
      return seesAll(user) && requestPath(request).startsWith('/movie/') && !request.is4k && media?.id && media.status === 3 &&
        standardOnly(media) && Number.isSafeInteger(media.serviceId) && media.serviceId! >= 0 ? ['stop', 'cancel'] : ['cancel']
    }
    if (request.status === 4) return ['retry', 'cancel']
  }
  return request.requestedBy?.id === user.id && request.status === 1 ? ['cancel'] : []
}
export async function decide(request: SeerrRequest, action: Decision) {
  const state = active, user = seerrUser.peek()
  if (!state || !current(state) || !decisions(request, user).includes(action)) throw Error('You can’t change this request.')
  const cancel = action === 'cancel'
  const confirmation = action === 'stop' ? { confirm: true, mediaType: 'movie', mediaId: request.media!.tmdbId, recordId: request.media!.id } : undefined
  await seerrGet('/request/' + request.id + (cancel ? '' : '/' + action), undefined, cancel ? 'DELETE' : 'POST', confirmation)
  check(state)
  const key = requestPath(request), removed = cancel || action === 'stop' || action === 'decline'
  const others = orders.peek().filter((one) => one.id !== request.id)
  orders.value = removed ? others : [{ ...request, status: 2 }, ...others]
  const remaining = others.filter((one) => requestPath(one) === key).map((one) => statusOf(one.media, one))
  remember(state, key, remaining.reduce((best, mark) => priority(mark) > priority(best) ? mark : best, removed ? '+' : 'Requested'))
}

export async function companion<T>(path: string, method = 'GET'): Promise<T> {
  const state = active
  if (!state?.user || !current(state)) throw changed()
  const controller = new AbortController(), timer = setTimeout(() => controller.abort(), 12000)
  try {
    const response = await fetch(state.base + '/bloom/transfers' + path, { method, headers: { Authorization: state.owner.authorization }, credentials: 'omit', redirect: 'error', cache: 'no-store', signal: controller.signal })
    if (!response.ok) throw Error('Live progress is unavailable.')
    const value = response.status === 204 ? undefined : await response.json()
    check(state)
    return value
  } finally { clearTimeout(timer) }
}
