import test from 'node:test'
import assert from 'node:assert/strict'
import { createServer } from 'node:http'
import { once } from 'node:events'
import { wait } from './setup.mjs'
import { relay } from '../seerr-relay.mjs'
const { app, close, start, top } = await import('../src/app.js')
const { Client } = await import('../src/api.js')
const { Page } = await import('../src/ui.js')
const { connectSeerr, listed, openDownloads, openExplore, requestSeerr, searchSeerr, seerrGet, showSeerr } = await import('../src/seerr.js')
const { choicesFor, progress, requests } = await import('../src/seerrRequests.js')
const { connected, toggleSeerr } = await import('../src/seerrClient.js')
const film = { id: 31, title: 'The movie', mediaType: 'movie', releaseDate: '2022-12-02', overview: 'Description' }
const series = { id: 31, name: 'The show', mediaType: 'tv', seasons: [0, 1, 2, 3, 4].map((seasonNumber) => ({ seasonNumber })), mediaInfo: { seasons: [{ seasonNumber: 1, status: 5 }], requests: [{ status: 1, seasons: [{ seasonNumber: 2 }] }] } }
const until = async (check) => { for (let i = 0; i < 150; i++) { if (check()) return; await wait(5) } assert.fail('Timed out') }
const line = (page) => page.line && page.line.choice

// The real HTTP boundary, including the server's SameSite and forgery-protection cookies.
async function fixture(t) {
  const reports = [], calls = [], shown = [], sessions = new Map()
  const state = { revoked: false, wrong: false, calls, shown, reports, paths: [] }
  const serve = async (server) => {
    server.listen(0, '127.0.0.1')
    await once(server, 'listening')
    t.after(() => { server.closeAllConnections(); server.close() })
    return 'http://127.0.0.1:' + server.address().port
  }
  const reply = (res, data, code = 200) => { res.writeHead(code, { 'content-type': 'application/json' }); res.end(JSON.stringify(data)) }
  const jellyfin = await serve(createServer((req, res) => {
    const token = req.headers.authorization
    if (!token || state.revoked) return reply(res, {}, 401)
    const user = token.includes('second') ? '2222' : '1111'
    if (req.url === '/Users/Me') return reply(res, { Id: user, Policy: state.policy })
    if (req.url.startsWith('/Items?')) {
      state.query = new URL(req.url, 'http://fixture').searchParams
      state.onScan?.()
      return reply(res, state.library)
    }
    if (req.url.startsWith('/QuickConnect/Authorize?code=')) {
      sessions.set(req.url.split('code=')[1], user)
      return reply(res, true)
    }
    reply(res, {}, 404)
  }))
  let n = 999999
  const seerr = await serve(createServer(async (req, res) => {
    const url = new URL(req.url, 'http://fixture'), path = url.pathname.slice('/api/v1'.length)
    calls.push(path)
    const cookies = req.headers.cookie || ''
    if (req.headers.authorization || req.headers['x-api-key']) reports.push('received Jellyfin credentials')
    if (path === '/settings/public') {
      res.setHeader('Set-Cookie', ['XSRF-TOKEN=a%2Bb; SameSite=Strict', '_csrf=csrf; HttpOnly'])
      return reply(res, { mediaServerType: 2, initialized: true, partialRequestsEnabled: true, applicationUrl: state.applicationUrl })
    }
    if (req.method !== 'GET' && (!cookies.includes('_csrf=csrf') || req.headers['x-xsrf-token'] !== 'a+b')) return reply(res, {}, 403)
    if (path === '/auth/jellyfin/quickconnect/initiate') { n--; return reply(res, { code: String(n), secret: 'secret' + n }) }
    let body = ''
    for await (const chunk of req) body += chunk
    if (path === '/auth/jellyfin/quickconnect/authenticate') {
      const id = sessions.get(JSON.parse(body).secret.slice(6))
      res.setHeader('Set-Cookie', 'connect.sid=' + id + '; SameSite=Lax; HttpOnly')
      return reply(res, { id: +id })
    }
    const id = (cookies.match(/connect.sid=(\d+)/) || [])[1]
    if (!id) return reply(res, {}, 401)
    if (path === '/auth/me') return reply(res, { id: +id, jellyfinUserId: state.wrong ? '3333' : id, permissions: state.permissions ?? 32 })
    if (path === '/search') { shown.push([id, url.searchParams.get('query')]); return reply(res, { results: [film, series] }) }
    if (path === '/movie/31') return reply(res, state.movie ?? film)
    if (path === '/request/7' && req.method === 'GET') return reply(res, state.request || {})
    if (req.method === 'DELETE') { state.removed ||= []; state.removed.push(path); return reply(res, {}) }
    if (path === '/tv/31') return reply(res, state.tv ?? series)
    if (path === '/request' && req.method === 'POST') {
      const order = JSON.parse(body)
      shown.push(order)
      return reply(res, { id: 7, media: { tmdbId: order.mediaId, mediaType: order.mediaType }, status: 1 })
    }
    if (path === '/request') return reply(res, { results: [{ id: 7, media: { tmdbId: 31, mediaType: 'tv' }, status: 1, requestedBy: { id: +id } }] })
    if (path.startsWith('/discover/')) return reply(res, { results: [film, series] })
    reply(res, { results: [] })
  }))
  let companion = await serve(relay(jellyfin, seerr))
  state.restart = async () => { companion = await serve(relay(jellyfin, seerr)) }
  const base = await serve(createServer(async (req, res) => {
    state.paths.push(req.url)
    if (state.before) await state.before(req)
    if (req.url === '/System/Info/Public') return reply(res, { Id: state.server || base })
    if (req.url === '/Users/Me') return reply(res, { Id: '1111' })
    if (!req.url.startsWith('/bloom/seerr/')) return reply(res, { Items: [], CustomPrefs: {} })
    const chunks = []
    for await (const chunk of req) chunks.push(chunk)
    const answer = await fetch(companion + req.url.slice('/bloom/seerr'.length), { method: req.method, headers: { Authorization: req.headers.authorization || '' }, body: chunks.length ? Buffer.concat(chunks) : undefined })
    if (answer.status === 401 && req.url.includes('filter=unavailable')) await wait(50)
    res.writeHead(answer.status)
    res.end(await answer.text())
  }))
  state.withAlias = async () => {
    const lan = await serve(createServer((req, res) => reply(res, {}, 404)))
    app.account = Object.assign({}, app.account, { base: lan, others: [base] })
    app.client = new Client(app.account)
  }
  state.use = (second = false) => {
    app.account = { server: base, user: second ? '2222' : '1111', token: second ? 'second' : 'first', base }
    app.client = new Client(app.account)
    start(new Page())
  }
  state.use()
  t.after(() => { start(new Page()); app.client = app.account = null })
  return state
}

test('the companion signs in once, on behalf of only the authenticated Jellyfin user', async (t) => {
  const state = await fixture(t)
  assert.deepEqual(await Promise.all([connectSeerr(), connectSeerr()]), [true, true])
  assert.equal(state.calls.filter((p) => p === '/settings/public').length, 1)
  const movies = await searchSeerr('Tom & Jerry: (Part 1)!')
  assert.deepEqual(movies.map((x) => x.Id), ['tmdb/movie/31', 'tmdb/tv/31'])
  state.use(true)
  await searchSeerr('another')
  assert.deepEqual(state.shown, [['1111', 'Tom & Jerry: (Part 1)!'], ['2222', 'another']])
  assert.deepEqual(state.reports, [])
  state.revoked = true
  assert.deepEqual(await searchSeerr('revoked'), [])
  assert.equal(state.shown.length, 2)
})

test('the relay links only to a published HTTPS page and never falls back to the internal address', async (t) => {
  const state = await fixture(t)
  const connect = async () => (await fetch(app.account.base + '/bloom/seerr/connect', {
    method: 'POST', headers: { Authorization: 'MediaBrowser Token="' + app.account.token + '"' },
  })).json()
  state.applicationUrl = 'https://viewer:password@requests.example/path'
  assert.equal((await connect()).applicationUrl, undefined)
  state.use(true)
  state.applicationUrl = 'https://requests.example/path'
  assert.equal((await connect()).applicationUrl, state.applicationUrl)
})

test('the relay serves film and series ratings only for supported paths', async (t) => {
  const state = await fixture(t)
  assert.equal(await connectSeerr(), true)
  for (const path of ['/movie/31/ratings', '/movie/31/ratingscombined', '/tv/31/ratings']) {
    await seerrGet(path)
    assert.equal(state.calls.at(-1), path)
  }
  for (const path of ['/tv/31/ratingscombined', '/movie/31/ratings/extra', '/movie/31/settings']) {
    await assert.rejects(seerrGet(path), { status: 404 })
    assert.ok(!state.calls.includes(path))
  }
})

test('a local address can use Bloom on a verified second address only', async (t) => {
  const state = await fixture(t)
  await state.withAlias()
  state.server = 'not-my-server'
  assert.equal(await connectSeerr(), false)
  assert.equal(state.calls.length, 0)
  state.server = null
  assert.equal(await connectSeerr(true), true)
  assert.equal(connected().id, 1111)
})

test('removing a verified alternate stops all further contact, even with the same Jellyfin client', async (t) => {
  const state = await fixture(t)
  await state.withAlias()
  assert.equal(await connectSeerr(), true)
  const previous = state.paths.slice()
  app.account = Object.assign({}, app.account, { others: [] })
  assert.ok(!connected())
  assert.deepEqual(await searchSeerr('private'), [])
  assert.deepEqual(state.paths, previous)
})

test('an alternate removed during verification receives no authorization or search', async (t) => {
  const state = await fixture(t)
  await state.withAlias()
  state.before = (req) => {
    if (req.url === '/System/Info/Public') app.account.others = []
  }
  assert.deepEqual(await searchSeerr('private'), [])
  assert.deepEqual(state.paths, ['/System/Info/Public'])
})

test('Seerr waits until network verification is complete before using the account', async (t) => {
  const state = await fixture(t)
  app.client.verifying = true
  assert.equal(await connectSeerr(), false)
  app.client.verifying = false
  app.client.offline = true
  assert.deepEqual(await searchSeerr('offline'), [])
  assert.deepEqual(state.paths, [])
  app.client.offline = false
  assert.equal(await connectSeerr(), true)
})

test('all five download reads share one new session after the companion restarts, even a late 401', async (t) => {
  const state = await fixture(t)
  assert.equal(await connectSeerr(), true)
  const before = connected()
  await state.restart()
  const downloads = await requests(true)
  assert.notEqual(connected(), before)
  assert.equal(connected().id, before.id)
  assert.deepEqual(downloads.map((x) => x.id), [7])
  assert.equal(state.paths.filter((path) => path === '/bloom/seerr/connect').length, 2)
  assert.equal(state.calls.filter((path) => path === '/request').length, 3)
  assert.equal(state.calls.filter((path) => path === '/media').length, 2)
})

test('a write to an expired session is never replayed', async (t) => {
  const state = await fixture(t)
  await connectSeerr()
  await state.restart()
  await assert.rejects(seerrGet('/request', null, 'POST', { mediaType: 'movie', mediaId: 31 }), { status: 401 })
  await connectSeerr()
  assert.equal(state.paths.filter((path) => path === '/bloom/seerr/request').length, 1)
  assert.deepEqual(state.shown, [])
})

test('wrong account, disallowed operations and missing credentials are refused', async (t) => {
  const state = await fixture(t)
  state.wrong = true
  assert.equal(await connectSeerr(), false)
  assert.equal(!!connected(), false)
  assert.equal((await fetch(app.account.base + '/bloom/seerr/connect', { method: 'POST' })).status, 401)
  state.wrong = false
  assert.equal(await connectSeerr(true), true)
  await assert.rejects(seerrGet('/settings/main'), { status: 404 })
  await assert.rejects(seerrGet('/request', null, 'POST', { mediaType: 'tv', mediaId: 4, seasons: [-1] }), { status: 400 })
  await assert.rejects(seerrGet('/media/32/file', null, 'DELETE'), { status: 404 })
  assert.ok(!state.calls.includes('/settings/main'))
})

test('the remote can select only the missing seasons and see the pending request', async (t) => {
  const state = await fixture(t)
  const page = requestSeerr(listed(series))
  await until(() => line(page) === 'send')
  assert.deepEqual(Array.from(page.chosen), [3])
  page.key('down')
  page.key('ok')
  page.key('up')
  page.key('ok')
  page.key('ok')
  await until(() => line(page) === 'Done')
  assert.deepEqual(state.shown, [{ mediaType: 'tv', mediaId: 31, is4k: false, seasons: [3, 4] }])
  close()
  const downloads = openDownloads()
  await until(() => downloads.lines.some((l) => l.choice === 7))
  downloads.focus(downloads.lines.find((l) => l.choice === 7))
  downloads.key('ok')
  assert.equal(top().words.words, 'Waiting for approval')
  assert.ok(top().lines.some((l) => l.choice === 'Cancel request'))
  top().focus(top().lines.find((l) => l.choice === 'Cancel request'))
  top().key('ok')
  assert.equal(line(top()), 'Keep request')
  top().key('ok')
  assert.ok(!state.calls.includes('/request/7'))
  close()
  close()
})

test('movie requests require a confirmation and do not send credentials to Seerr', async (t) => {
  const state = await fixture(t)
  const page = requestSeerr(listed(film))
  await until(() => line(page) === 'Request')
  assert.equal(state.shown.length, 0)
  page.key('ok')
  await until(() => line(page) === 'Done')
  assert.deepEqual(state.shown, [{ mediaType: 'movie', mediaId: 31, is4k: false }])
  assert.deepEqual(state.reports, [])
})

test('Explore opens unowned titles using their TMDB kind, and never tries to play them', async (t) => {
  await fixture(t)
  const page = openExplore()
  await until(() => page.ready)
  const item = page.lines.slice(1).flatMap((row) => row.items).find((x) => x.Id === 'tmdb/movie/31')
  assert.ok(item)
  const detail = showSeerr(item)
  await until(() => detail.info)
  assert.equal(detail.target, null)
  detail.key('ok')
  await until(() => line(top()) === 'Request')
  assert.equal(app.player, null)
})

test('turning requests off leaves local downloads available and is scoped to this account', async (t) => {
  const state = await fixture(t)
  window.indexedDB = {}
  try {
    await toggleSeerr(false)
    assert.deepEqual(await searchSeerr('skipped'), [])
    const downloads = openDownloads()
    await until(() => downloads.lines.length > 1)
    assert.equal(line(downloads), 'On this TV')
    assert.deepEqual(state.calls, [])
    state.use(true)
    assert.equal(await connectSeerr(), true)
  } finally { delete window.indexedDB }
})

test('special episodes honor server preferences and a season pack counts once', () => {
  assert.deepEqual(choicesFor(series, {}).map((x) => x.state), ['Available', 'Requested', null, null])
  assert.equal(choicesFor(series, { enableSpecialEpisodes: true })[0].number, 0)
  const bundle = { downloadId: 'pack', size: 100, sizeLeft: 50 }
  assert.equal(progress({ media: { downloadStatus: [bundle, bundle, { downloadId: 'other', size: 100, sizeLeft: 0 }] } }), '75%')
})

const confirm = { mediaId: 31, mediaType: 'movie', recordId: 54, confirm: true }
async function management(t) {
  const state = await fixture(t)
  state.policy = { IsDisabled: false, EnableAllFolders: true }
  state.permissions = 16
  state.library = { Items: [{ Id: 'other', Name: 'Another film', Type: 'Movie', ProviderIds: { Tmdb: '32' } }], TotalRecordCount: 1 }
  const media = { id: 54, mediaType: 'movie', tmdbId: 31, serviceId: 0, status: 3 }
  state.movie = { ...film, mediaInfo: media, externalIds: { imdbId: 'tt1234567' } }
  state.request = { id: 7, status: 2, type: 'movie', media: { ...media } }
  assert.equal(await connectSeerr(), true)
  return state
}
const stop = (body = confirm) => seerrGet('/request/7/stop', null, 'POST', body)
const again = () => seerrGet('/request/again', null, 'POST', confirm)

test('the relay can stop only the confirmed outstanding movie, then cancel its request', async (t) => {
  const state = await management(t)
  await stop()
  assert.deepEqual(state.removed, ['/media/54/file', '/request/7'])
  assert.equal(state.query.get('includeItemTypes'), 'Movie')
  assert.equal(state.query.get('userId'), '1111')
  assert.equal(state.query.get('collapseBoxSetItems'), 'false')
  assert.deepEqual(state.reports, [])
  await assert.rejects(seerrGet('/media/54', null, 'DELETE'), { status: 404 })
  await assert.rejects(seerrGet('/media/54/file', null, 'DELETE'), { status: 404 })
})

test('a cached permission or request cannot authorize a stop after access, status or identity changes', async (t) => {
  const state = await management(t)
  await assert.rejects(stop({ ...confirm, confirm: false }), { status: 400 })
  await assert.rejects(stop({ ...confirm, recordId: 55 }), { status: 409 })
  await assert.rejects(stop({ ...confirm, mediaType: 'tv', seasons: [1] }), { status: 400 })
  state.permissions = 32
  await assert.rejects(stop(), { status: 403 })
  state.permissions = 2
  state.wrong = true
  await assert.rejects(stop(), { status: 403 })
  state.wrong = false
  state.policy.BlockedTags = ['private']
  await assert.rejects(stop(), { status: 403 })
  state.policy.BlockedTags = []
  state.request.media.id++
  await assert.rejects(stop(), { status: 409 })
  state.request.media.id--
  state.request.status = 1
  await assert.rejects(stop(), { status: 409 })
  state.request.status = 2
  state.movie.mediaInfo.status = 5
  await assert.rejects(stop(), { status: 409 })
  assert.equal(state.removed, undefined)
})

test('an incomplete library or a plausible unidentified copy prevents removing files', async (t) => {
  const state = await management(t)
  state.library.TotalRecordCount = 2
  await assert.rejects(stop(), { status: 409 })
  state.library.TotalRecordCount = 1
  for (const item of [
    { ProviderIds: { Tmdb: '31' } }, { ProviderIds: { Imdb: 'tt1234567' } }, { Name: 'The Móvie 2022 1080p' },
    { OriginalTitle: 'The Movie', ProductionYear: 2021 }, { Name: 'THE MOVIE', ProviderIds: { Tmdb: '32' } },
  ]) {
    state.library.Items = [{ Id: 'one', Name: 'Something', Type: 'Movie', ...item }]
    await assert.rejects(stop(), { status: 409 })
  }
  assert.equal(state.removed, undefined)
})

test('a confirmed re-request forgets only a stale Seerr entry, never files', async (t) => {
  const state = await management(t)
  await assert.rejects(again(), { status: 409 })
  state.movie.mediaInfo.status = 5
  state.movie.mediaInfo.jellyfinMediaId = state.library.Items[0].Id
  await assert.rejects(again(), { status: 409 })
  state.movie.mediaInfo.jellyfinMediaId = 'gone'
  state.movie.mediaInfo.downloadStatus = [{ title: 'Coming in' }]
  await assert.rejects(again(), { status: 409 })
  state.movie.mediaInfo.downloadStatus = []
  assert.equal(state.removed, undefined)
  await again()
  assert.deepEqual(state.removed, ['/media/54'])
  assert.deepEqual(state.shown, [{ mediaType: 'movie', mediaId: 31, is4k: false }])
})

test('neither action touches a competing request or a 4K copy, even if it appears during the library scan', async (t) => {
  const state = await management(t)
  const media = state.movie.mediaInfo
  for (const action of [again, stop]) {
    media.status = action === again ? 5 : 3
    for (const extra of [{ status4k: 5 }, { status4k: 3 }, { downloadStatus4k: [{}] }, { requests: [{ id: 88, status: 2 }] }, { requests: [{ id: 88, status: 1 }] }]) {
      state.onScan = () => Object.assign(media, extra)
      await assert.rejects(action(), { status: 409 })
      for (const key of Object.keys(extra)) delete media[key]
    }
  }
  state.onScan = () => { state.request.status = 5 }
  await assert.rejects(stop(), { status: 409 })
  state.request.status = 2
  state.onScan = () => { state.policy.EnableAllFolders = false }
  await assert.rejects(stop(), { status: 403 })
  assert.equal(state.removed, undefined)
})

test('requesting a missing show again verifies the seasons before clearing the stale entry', async (t) => {
  const state = await management(t)
  state.tv = { ...series, mediaInfo: { ...state.movie.mediaInfo, mediaType: 'tv', status: 4, seasons: [{ seasonNumber: 1, status: 3 }] } }
  state.library.Items[0].Type = 'Series'
  const request = (seasons) => seerrGet('/request/again', null, 'POST', { ...confirm, mediaType: 'tv', seasons })
  await assert.rejects(request([1]), { status: 409 })
  state.tv.mediaInfo.seasons[0].status = 5
  for (const seasons of [[], [0], [9]]) await assert.rejects(request(seasons), { status: 400 })
  assert.equal(state.removed, undefined)
  await request([1, 2])
  assert.deepEqual(state.removed, ['/media/54'])
  assert.deepEqual(state.shown, [{ mediaType: 'tv', mediaId: 31, is4k: false, seasons: [1, 2] }])
})
