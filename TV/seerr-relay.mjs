// Packaged TV apps have no site of their own. Seerr's SameSite cookies therefore
// need to stay on the web server, one session per Jellyfin sign-in.
import { createHash } from 'node:crypto'
import { createServer } from 'node:http'
import { pathToFileURL } from 'node:url'

const routes = {
  GET: /^\/(?:search|discover\/(?:trending|(?:movies|tv)(?:\/upcoming)?)|(?:movie|tv)\/\d+(?:\/(?:recommendations|similar))?|person\/\d+(?:\/combined_credits)?|collection\/\d+|request|media)$/,
  POST: /^\/(?:connect|disconnect|request(?:\/\d+\/(?:approve|decline|retry))?)$/,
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
  return { send, info: { id, permissions, displayName, jellyfinUserId, enableSpecialEpisodes, partialRequestsEnabled } }
}

async function order(req) {
  const chunks = []
  let size = 0
  for await (const chunk of req) {
    size += chunk.length
    requireThat(size <= 8192, 413, 'Request is too large.')
    chunks.push(chunk)
  }
  let body
  try { body = JSON.parse(Buffer.concat(chunks)) } catch { /* Rejected below. */ }
  const { mediaType, mediaId, seasons } = body || {}
  requireThat(['movie', 'tv'].includes(mediaType) && Number.isSafeInteger(mediaId) && mediaId > 0, 400, 'Invalid title.')
  if (mediaType === 'movie') return { mediaType, mediaId, is4k: false }
  requireThat(Array.isArray(seasons) && seasons.length && seasons.every((n) => Number.isSafeInteger(n) && n >= 0), 400, 'Choose a season.')
  return { mediaType, mediaId, is4k: false, seasons }
}

export function relay(jellyfin, seerr) {
  const sessions = new Map()
  async function serve(req) {
    const [path, query] = req.url.split('?'), { method } = req
    requireThat(Object.hasOwn(routes, method) && routes[method].test(path) && !req.url.includes('#'), 404, 'Unknown request.')
    const auth = req.headers.authorization
    requireThat(/^MediaBrowser Token="[^"]+"$/.test(auth), 401, 'Sign in to Jellyfin.')
    // A revoked sign-in must stop working here too. The Jellyfin credentials never go to Seerr.
    const headers = { Authorization: auth }, user = plain((await getJSON(jellyfin + '/Users/Me', { headers })).Id)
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
    if (path === '/connect') return client.info
    const body = method === 'POST' && path === '/request' ? await order(req) : undefined
    try { return await client.send(path + (method === 'GET' && query ? '?' + query : ''), method, body) } catch (error) {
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
