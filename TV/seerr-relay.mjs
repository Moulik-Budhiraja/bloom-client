// Packaged TV apps have no site of their own. Seerr's SameSite cookies therefore
// need to stay on the web server, one session per Jellyfin sign-in.
import { createHash } from 'node:crypto'
import { createServer } from 'node:http'
import { pathToFileURL } from 'node:url'

const routes = {
  GET: /^\/(?:search|discover\/(?:trending|(?:movies|tv)(?:\/upcoming)?)|(?:movie|tv)\/\d+(?:\/(?:recommendations|similar|ratings))?|movie\/\d+\/ratingscombined|person\/\d+(?:\/combined_credits)?|collection\/\d+|request|media)$/,
  POST: /^\/(?:connect|disconnect|request(?:\/again|\/\d+\/(?:approve|decline|retry|stop))?)$/,
  DELETE: /^\/request\/\d+$/,
}
const plain = (id) => String(id || '').toLowerCase().replace(/-/g, '')
function requireThat(ok, status, message) { if (!ok) throw Object.assign(new Error(message), { status }) }

async function getJSON(url, options, jar) {
  const reply = await fetch(url, { ...options, redirect: 'error', signal: AbortSignal.timeout(15000) })
  if (jar) for (const cookie of reply.headers.getSetCookie()) {
    const part = cookie.split(';')[0], at = part.indexOf('='), name = part.slice(0, at)
    if (['connect.sid', 'XSRF-TOKEN', '_csrf'].includes(name)) jar.set(name, part.slice(at + 1))
  }
  const body = await reply.text()
  let data
  try { data = body && JSON.parse(body) } catch { /* A proxy's error page. */ }
  requireThat(reply.ok && !(reply.status === 202 && data?.message), reply.ok ? 409 : reply.status, data?.message || 'The server refused the request.')
  requireThat(!body || data !== undefined, 502, 'The server sent an unreadable response.')
  return data || {}
}

function session(seerr) {
  const cookies = new Map()
  return async (path, method = 'GET', body) => {
    const headers = { Accept: 'application/json', Cookie: Array.from(cookies, ([name, value]) => name + '=' + value).join('; ') }
    if (body) headers['Content-Type'] = 'application/json'
    if (method !== 'GET' && cookies.has('XSRF-TOKEN')) headers['X-XSRF-TOKEN'] = decodeURIComponent(cookies.get('XSRF-TOKEN'))
    return getJSON(seerr + '/api/v1' + path, { method, headers, body: body && JSON.stringify(body) }, cookies)
  }
}

async function signIn(seerr, jellyfin, headers, user) {
  const send = session(seerr), info = await send('/settings/public')
  requireThat(info.initialized && info.mediaServerType === 2, 503, 'Set up Jellyfin in Seerr first.')
  const { code, secret } = await send('/auth/jellyfin/quickconnect/initiate', 'POST')
  requireThat(/^\d{6}$/.test(code) && secret, 502, 'Seerr could not start Quick Connect.')
  await getJSON(jellyfin + '/QuickConnect/Authorize?code=' + code, { method: 'POST', headers })
  await send('/auth/jellyfin/quickconnect/authenticate', 'POST', { secret })
  const me = await send('/auth/me')
  requireThat(me.id && plain(me.jellyfinUserId) === user, 403, 'That Seerr account belongs to a different user.')
  const { id, permissions, displayName, jellyfinUserId } = me
  const { enableSpecialEpisodes, partialRequestsEnabled } = info
  // Link only to the address the administrator published. The relay's own upstream may be private.
  let applicationUrl
  try {
    const link = new URL(info.applicationUrl)
    if (link.protocol === 'https:' && !link.username && !link.password && !link.search && !link.hash) applicationUrl = link.href
  } catch { /* No public page configured. */ }
  return { send, info: { id, permissions, displayName, jellyfinUserId, enableSpecialEpisodes, partialRequestsEnabled, applicationUrl } }
}

async function read(req) {
  const chunks = []
  let size = 0
  for await (const chunk of req) {
    size += chunk.length
    requireThat(size <= 8192, 413, 'Request is too large.')
    chunks.push(chunk)
  }
  let body
  try { body = JSON.parse(Buffer.concat(chunks)) } catch { /* Rejected below. */ }
  return body || {}
}

function order({ mediaType, mediaId, seasons }) {
  requireThat(['movie', 'tv'].includes(mediaType) && Number.isSafeInteger(mediaId) && mediaId > 0, 400, 'Invalid title.')
  if (mediaType === 'movie') return { mediaType, mediaId, is4k: false }
  requireThat(Array.isArray(seasons) && seasons.length && seasons.every((n) => Number.isSafeInteger(n) && n >= 0), 400, 'Choose a season.')
  return { mediaType, mediaId, is4k: false, seasons }
}

function seesAll(policy) {
  return policy?.IsDisabled === false && policy.EnableAllFolders === true && policy.MaxParentalRating == null &&
    [policy.BlockedMediaFolders, policy.BlockedTags, policy.AllowedTags, policy.BlockUnratedItems].every((list) => list == null || Array.isArray(list) && !list.length)
}

// An unrecognized file can have no TMDB number, or the wrong one. Check the entire library before touching a download.
function absent(details, library, kind) {
  const type = kind === 'movie' ? 'Movie' : 'Series'
  const normalize = (value) => (value || '').normalize('NFD').toLowerCase().replace(/[^\p{L}\p{N}]/gu, '')
  const names = [details.title, details.originalTitle, details.name, details.originalName].map(normalize).filter(Boolean)
  const year = Number((details.releaseDate || details.firstAirDate || '').slice(0, 4))
  const { Items, TotalRecordCount } = library
  if (!names.length || !Array.isArray(Items) || !Items.length || Items.length !== TotalRecordCount) return false
  return Items.every((item) => {
    if (item.Type !== type || !item.Id || !item.Name) return false
    if (plain(item.Id) === plain(details.mediaInfo.jellyfinMediaId) || Number(item.ProviderIds?.Tmdb) === details.id) return false
    if (details.externalIds?.imdbId && item.ProviderIds?.Imdb === details.externalIds.imdbId) return false
    const named = [item.Name, item.OriginalTitle].map(normalize).some((name) => names.some((one) => name === one || !item.ProviderIds?.Tmdb && name.startsWith(one)))
    return !named || year && item.ProductionYear && Math.abs(year - item.ProductionYear) > 1
  })
}

// The browser can cancel a specific movie request or ask again for a missing title. It cannot name an arbitrary file to delete.
async function guardedChange({ req, path, client, jellyfin, headers, account, current }) {
  const body = await read(req)
  const { recordId, mediaType, mediaId } = body, again = path === '/request/again'
  const next = order(body), number = Number(path.split('/')[2])
  requireThat(body.confirm === true && Number.isSafeInteger(recordId) && recordId > 0, 400, 'Confirm the title first.')
  requireThat(again || mediaType === 'movie' && Number.isSafeInteger(number) && number > 0, 400, 'Only a movie download can be stopped.')
  const user = plain(account.Id), send = client.send
  const checkAccess = (who, manager) => {
    requireThat(current() && user === plain(who.Id) && seesAll(who.Policy) && manager.id === client.info.id &&
      user === plain(manager.jellyfinUserId) && (manager.permissions & (2 | 16)), 403, 'A request manager with access to the whole library is needed.')
  }
  checkAccess(account, await send('/auth/me'))
  const matches = (media) => media?.id === recordId && media.mediaType === mediaType && media.tmdbId === mediaId
  const changed = 'This request has changed. Refresh and try again.'
  const checkTitle = async () => {
    const [details, request] = await Promise.all([send('/' + mediaType + '/' + mediaId), again ? null : send('/request/' + number)])
    const media = details.mediaInfo
    const safeVersion = (one) => (one.status4k == null || one.status4k === 1) && !one.downloadStatus4k?.length
    requireThat(details.id === mediaId && matches(media) && safeVersion(media) &&
      !media.requests?.some((r) => (again || r.id !== number || r.is4k) && [1, 2].includes(r.status)), 409, changed)
    if (again) {
      requireThat([4, 5].includes(media.status) && !media.downloadStatus?.length &&
        !media.seasons?.some((one) => !safeVersion(one) || [2, 3].includes(one.status)), 409, changed)
      if (mediaType === 'tv') {
        const choices = (details.seasons || []).map((one) => one.seasonNumber).filter((n) => n > 0 || n === 0 && client.info.enableSpecialEpisodes)
        requireThat(next.seasons.every((n) => choices.includes(n)) && (client.info.partialRequestsEnabled !== false || choices.every((n) => next.seasons.includes(n))), 400, 'Check the seasons you selected.')
      }
    } else {
      requireThat(request.id === number && request.status === 2 && request.type === 'movie' && !request.is4k &&
        matches(request.media) && safeVersion(request.media) && request.media.status === 3 &&
        media.status === 3 && Number.isSafeInteger(media.serviceId) && media.serviceId >= 0, 409, changed)
    }
    return details
  }
  await checkTitle()
  const query = new URLSearchParams({ userId: user, recursive: 'true', includeItemTypes: mediaType === 'movie' ? 'Movie' : 'Series',
    fields: 'OriginalTitle,ProviderIds', enableImages: 'false', collapseBoxSetItems: 'false', enableTotalRecordCount: 'true' })
  const library = await getJSON(jellyfin + '/Items?' + query, { headers })
  const [details, who, manager] = await Promise.all([checkTitle(), getJSON(jellyfin + '/Users/Me', { headers }), send('/auth/me')])
  checkAccess(who, manager)
  requireThat(absent(details, library, mediaType), 409, 'Bloom couldn’t confirm that this title is missing from the library.')
  if (again) {
    await send('/media/' + recordId, 'DELETE')
    return send('/request', 'POST', next)
  }
  await send('/media/' + recordId + '/file', 'DELETE')
  return send('/request/' + number, 'DELETE')
}

export function relay(jellyfin, seerr) {
  const sessions = new Map()
  async function serve(req) {
    const [path, query] = req.url.split('?'), { method } = req
    requireThat(Object.hasOwn(routes, method) && routes[method].test(path) && !req.url.includes('#'), 404, 'Unknown request.')
    const auth = req.headers.authorization
    requireThat(/^MediaBrowser Token="[^"]+"$/.test(auth), 401, 'Sign in to Jellyfin.')
    // A revoked sign-in must stop working here too. The Jellyfin credentials never go to Seerr.
    const headers = { Authorization: auth }, account = await getJSON(jellyfin + '/Users/Me', { headers }), user = plain(account.Id)
    requireThat(user, 401, 'Sign in to Jellyfin.')
    const key = createHash('sha256').update(auth).digest('hex') + user
    let entry = sessions.get(key)
    if (path === '/disconnect') { sessions.delete(key); return {} }
    if (!entry) {
      requireThat(path === '/connect', 401, 'Reconnect to Seerr.')
      if (sessions.size >= 500) sessions.delete(sessions.keys().next().value)
      entry = signIn(seerr, jellyfin, headers, user)
      sessions.set(key, entry)
    }
    let client
    try { client = await entry } catch (error) { if (sessions.get(key) === entry) sessions.delete(key); throw error }
    if (path === '/connect') return { ...client.info, seesAll: seesAll(account.Policy) }
    const body = method === 'POST' && path === '/request' ? order(await read(req)) : undefined
    try {
      if (path === '/request/again' || path.endsWith('/stop')) {
        return await guardedChange({ req, path, client, jellyfin, headers, account, current: () => sessions.get(key) === entry && !req.socket.destroyed })
      }
      return await client.send(path + (method === 'GET' && query ? '?' + query : ''), method, body)
    } catch (error) {
      if ([401, 403].includes(error.status)) {
        // A permission error isn't an expired session.
        try { await client.send('/auth/me') } catch (check) {
          if ([401, 403].includes(check.status)) { if (sessions.get(key) === entry) sessions.delete(key); check.status = 401 }
          throw check
        }
      }
      throw error
    }
  }
  return createServer(async (req, res) => {
    res.setHeader('Cache-Control', 'no-store')
    res.setHeader('Content-Type', 'application/json')
    try { res.end(JSON.stringify(await serve(req))) } catch (error) {
      res.statusCode = error.status || 502
      res.end(JSON.stringify({ message: error.status ? error.message : 'Couldn’t reach the server.' }))
    }
  })
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const root = (name) => new URL(process.env[name]).href.replace(/\/+$/, '')
  relay(root('JELLYFIN'), root('SEERR')).listen(8081)
}
