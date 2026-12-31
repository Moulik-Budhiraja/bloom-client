// TVs don't share a browser origin with Seerr. Bloom's web server keeps its cookies.
import { app } from './app.js'
import { accountKey, read, write } from './store.js'
import { sameId } from './remote.js'
import { poster } from './art.js'
import { checkAddress, locations } from './accounts.js'

const notHere = 'Requests need Seerr on your Bloom web server.'
let current
const key = () => 'requests off ' + accountKey(app.account)
const online = () => app.account && app.client && !app.client.offline && !app.client.verifying
// The account's addresses can change without replacing its Jellyfin client.
const addresses = () => JSON.stringify([accountKey(app.account), locations(app.account)])
const active = (state) => current === state && online() && app.client === state.client && addresses() === state.addresses
const check = (state) => { if (!active(state)) throw Error('The account changed.') }
export const sameUser = (a, b) => !!a && !!b && a.id === b.id && sameId(a.jellyfinUserId, b.jellyfinUserId)
export const connected = () => current && active(current) && current.user
export const isConnected = () => !!connected()
export const enabled = () => !read(key())

async function send(state, base, path, query, method = 'GET', body) {
  check(state)
  const stop = window.AbortController ? new AbortController() : null
  const headers = { Accept: 'application/json', Authorization: state.client.authorization }
  if (body) headers['Content-Type'] = 'application/json'
  const plain = (s) => encodeURIComponent(s).replace(/[!'()*]/g, (x) => '%' + x.charCodeAt(0).toString(16).toUpperCase())
  const params = Object.keys(query || {}).map((k) => plain(k) + '=' + plain(query[k])).join('&')
  let timer
  const run = async () => {
    const response = await fetch(base + '/bloom/seerr' + path + (params ? '?' + params : ''), {
      method, headers, credentials: 'omit', redirect: 'error', cache: 'no-store',
      body: body && JSON.stringify(body), signal: stop ? stop.signal : undefined,
    })
    const text = await response.text()
    check(state)
    let data
    try { data = JSON.parse(text) } catch { /* No companion installed. */ }
    if (!response.ok || !data || typeof data !== 'object') throw Object.assign(Error((data && data.message) || notHere), { status: response.status })
    return data
  }
  try {
    return await Promise.race([run(), new Promise((resolve, reject) => {
      timer = setTimeout(() => { if (stop) stop.abort(); reject(Error('Seerr didn’t answer.')) }, 20000)
    })])
  } finally { clearTimeout(timer) }
}

async function discover(state) {
  const { account } = app
  for (const base of locations(account)) {
    if (!active(state)) { state.retryAt = Date.now(); return false }
    try {
      if (base !== account.base) await checkAddress(account, base, () => active(state))
      const user = await send(state, base, '/connect', null, 'POST')
      if (!user.id || !sameId(user.jellyfinUserId, account.user)) continue
      check(state)
      state.base = base
      state.user = user
      return true
    } catch (e) { state.problem = e.status && e.status !== 404 ? e.message : notHere }
  }
  state.retryAt = Date.now() + 60000
  return false
}

export async function connectSeerr(again = false) {
  if (!online() || !enabled()) { current = null; return false }
  if (current && active(current)) {
    if (current.user) return true
    if (!again && (!current.retryAt || current.retryAt > Date.now())) return current.job
  }
  const state = current = { client: app.client, addresses: addresses(), problem: notHere }
  state.job = discover(state)
  return state.job
}

export function toggleSeerr(on) {
  const state = current
  write(key(), !on)
  if (!on && isConnected()) send(state, state.base, '/disconnect', null, 'POST').catch(() => {})
  current = null
  return connectSeerr(true)
}

export const issue = () => enabled() ? (current && active(current) ? current.problem : notHere) : 'Requests are off on this TV.'

export async function seerrGet(path, query, method = 'GET', body) {
  const { client } = app
  if (!(await connectSeerr()) || app.client !== client || !isConnected()) throw Error(issue())
  const state = current, { job, user } = state
  try { return await send(state, state.base, path, query, method, body) } catch (e) {
    // Every read that saw the expired session shares one sign-in, even when
    // a late 401 arrives after the replacement session is already ready.
    if (e.status !== 401 || !active(state)) throw e
    if (state.job === job) {
      state.user = null
      state.job = discover(state)
    }
    if (method !== 'GET' || !(await state.job) || !active(state) || !sameUser(user, state.user)) throw e
    return send(state, state.base, path, query)
  }
}

/** TMDB has separate numbers for movies, shows and people. */
export function listed(title, fallbackKind = 'movie') {
  const kind = title.mediaType || fallbackKind, type = { movie: 'Movie', tv: 'Series', person: 'Person' }[kind]
  const name = title.title || title.name || title.originalTitle || title.originalName
  if (typeof type !== 'string' || !name || title.adult || !Number.isSafeInteger(title.id) || title.id < 1) return null
  const date = title.releaseDate || title.firstAirDate || ''
  const item = {
    Id: 'tmdb/' + kind + '/' + title.id, Name: name, Type: type, ProductionYear: parseInt(date.slice(0, 4), 10) || null,
    Overview: title.overview || title.biography, ProviderIds: { Tmdb: String(title.id) }, Seerr: Object.assign({}, title, { mediaType: kind }),
  }
  if (date) item.PremiereDate = date
  item.OriginalTitle = title.originalTitle || title.originalName
  const studios = kind === 'tv' ? title.networks : title.productionCompanies
  if (studios) item.Studios = studios.map((x) => ({ Name: x.name }))
  const ratings = (title.contentRatings || title.releases || {}).results || []
  const us = ratings.find((x) => x.iso_3166_1 === 'US')
  if (us) item.OfficialRating = us.rating || (us.release_dates || []).map((x) => x.certification).find(Boolean)
  if (kind === 'tv') {
    item.Status = ['Returning Series', 'In Production'].includes(title.status) ? 'Continuing' : title.status
    if (title.status === 'Ended') item.EndDate = title.lastAirDate
  }
  if (title.voteCount && Number.isFinite(title.voteAverage)) item.CommunityRating = title.voteAverage
  if (title.tagline) item.Taglines = [title.tagline]
  if (title.genres) item.Genres = title.genres.map((x) => x.name).filter(Boolean)
  if (title.runtime) item.RunTimeTicks = title.runtime * 600000000
  return item
}
export const pathFor = (item) => {
  const id = Number(item.ProviderIds && item.ProviderIds.Tmdb)
  if (!Number.isSafeInteger(id) || id < 1 || !['Movie', 'Series', 'Person'].includes(item.Type)) return ''
  return '/' + (item.Type === 'Movie' ? 'movie' : item.Type === 'Series' ? 'tv' : 'person') + '/' + id
}

export function seerrCard(item) {
  const value = item.Seerr, media = value.mediaInfo || {}
  const status = item.Type === 'Person' ? value.character || value.job || '' : ['', '', 'Pending', 'Requested', 'Partial', 'Available'][media.status] || '+ Request'
  return { title: item.Name, picture: poster(item, 500), line: [item.ProductionYear, status].filter(Boolean).join(' · ') }
}

export async function searchSeerr(words) {
  if (!words) return []
  try { return (await seerrGet('/search', { query: words, page: 1 })).results.map((x) => listed(x)).filter(Boolean) } catch { return [] }
}

export async function similarSeerr(item) {
  const path = pathFor(item)
  if (!path || item.Type === 'Person') return []
  try {
    const answer = await seerrGet(path + '/recommendations', { page: 1 })
    return answer.results.map((x) => listed(x, item.Type === 'Series' ? 'tv' : 'movie')).filter(Boolean)
  } catch { return [] }
}
