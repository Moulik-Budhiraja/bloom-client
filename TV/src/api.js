// Talks to one Jellyfin server as one user.
import { read, write } from './store.js'
import { deviceName } from './tv.js'

export const TICKS = 10000000
const ROW = 'PrimaryImageAspectRatio'
const GRID = 'PrimaryImageAspectRatio'
const IMAGES = 'Primary,Backdrop,Thumb,Logo'

const deviceId = read('device') || Array.from(crypto.getRandomValues(new Uint8Array(16)), (n) => (n + 256).toString(16).slice(1)).join('')
write('device', deviceId)

export class ServerError extends Error {
  constructor(status, message) {
    super(message || (status ? `The server returned error ${status}.` : 'Can’t reach the server.'))
    this.status = status
    /** Whether it may well answer the next time. What it says itself stands, such as that the sign-in has expired. */
    this.isAway = [0, 502, 503, 504].includes(status)
  }
}

export function isAtLeast(version, wanted) {
  const a = String(version).split('.').map((n) => parseInt(n, 10) || 0), b = wanted.split('.').map(Number)
  for (let i = 0; i < Math.max(a.length, b.length); i++) if ((a[i] || 0) !== (b[i] || 0)) return (a[i] || 0) > (b[i] || 0)
  return true
}

function within(ms, promise) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new ServerError(0)), ms)
    promise.then((v) => { clearTimeout(timer); resolve(v) }, (e) => { clearTimeout(timer); reject(e) })
  })
}

/** The words of an answer. A big one can take long on a slow line, but once nothing has come for `wait` ms the rest won't either. */
async function wordsOf(answer, wait) {
  if (!answer.body) return within(wait, answer.text())
  const reader = answer.body.getReader(), decoder = new TextDecoder()
  let words = ''
  try {
    for (;;) {
      const { done, value } = await within(wait, reader.read())
      if (done) return words + decoder.decode()
      words += decoder.decode(value, { stream: true })
    }
  } catch (e) {
    // Or it holds on to one of the few connections there are.
    reader.cancel().catch(() => {})
    throw e
  }
}

/** Turns what someone typed into the addresses it could mean, best first. */
export function addresses(text) {
  let typed = text.trim().replace(/\/+$/, '').replace(/\/web(\/.*)?$/, '')
  if (!typed) return []
  if (/^https?:\/\//i.test(typed)) return /:\d+(\/|$)/.test(typed.slice(8)) ? [typed] : [typed, typed.replace(/^(https?:\/\/[^/]+)/i, '$1:8096')]
  const hasPort = /:\d+/.test(typed), slash = typed.indexOf('/'), host = slash < 0 ? typed : typed.slice(0, slash), path = slash < 0 ? '' : typed.slice(slash)
  return hasPort ? [`http://${typed}`, `https://${typed}`] : [`http://${host}:8096${path}`, `https://${typed}`, `http://${typed}`]
}

// What pages use of a title. Servers send several times as much, and all of it is compared and kept.
const KEPT = ['Id', 'Name', 'Type', 'CollectionType', 'SeriesId', 'SeriesName', 'SeasonId', 'IndexNumber', 'ParentIndexNumber', 'ProductionYear', 'EndDate', 'Status', 'Overview', 'RunTimeTicks', 'LocationType', 'ExtraType', 'OfficialRating', 'Taglines', 'Role',
  'PremiereDate', 'CommunityRating', 'ProviderIds', 'Album', 'AlbumId', 'AlbumPrimaryImageTag', 'AlbumArtist', 'Artists', 'ArtistItems', 'AlbumArtists', 'MediaType', 'PlaylistItemId', 'IsFolder', 'CanDownload', 'Container', 'Number', 'ChannelNumber',
  'ImageTags', 'PrimaryImageTag', 'SeriesPrimaryImageTag', 'ParentPrimaryImageItemId', 'ParentPrimaryImageTag', 'ParentBackdropItemId', 'ParentThumbItemId', 'ParentThumbImageTag', 'ParentLogoItemId', 'ParentLogoImageTag']
const MARKS = ['Played', 'IsFavorite', 'PlaybackPositionTicks', 'UnplayedItemCount', 'PlayedPercentage']
function pick(from, keys) {
  const to = {}
  for (const key of keys) if (from[key] != null) to[key] = from[key]
  return to
}
export function trim(item) {
  const to = pick(item, KEPT), blurs = item.ImageBlurHashes
  if (item.UserData) to.UserData = pick(item.UserData, MARKS)
  // Only the first of several is ever shown.
  for (const key of ['BackdropImageTags', 'ParentBackdropImageTags']) if (item[key] && item[key].length) to[key] = item[key].slice(0, 1)
  if (blurs && (blurs.Primary || blurs.Backdrop)) to.ImageBlurHashes = { Primary: blurs.Primary, Backdrop: blurs.Backdrop && pick(blurs.Backdrop, (to.BackdropImageTags || []).concat(to.ParentBackdropImageTags || [])) }
  if (item.CurrentProgram) to.CurrentProgram = { Name: item.CurrentProgram.Name }
  if (item.People) to.People = item.People.map(trim)
  return to
}
const trimAll = (list) => (list || []).map(trim)

export class Client {
  /** `account` has the server's address and version, and the user's id and token once there is one. */
  constructor(account) {
    this.base = account.base
    this.accessToken = account.token || ''
    this.user = account.user || ''
    this.version = account.version || '10.8.0'
    // 10.9 moved what belongs to a user from /Users/{id}/… to paths of its own.
    this.isModern = isAtLeast(this.version, '10.9')
    this.deviceId = account.deviceId || deviceId
    this.asked = new Map()
    /** How many times the server has answered, if only to say no. */
    this.answers = 0
  }

  // Network changes can put another server at the same address. This covers the socket
  // and stream URLs as well as requests that use the Authorization header.
  get token() { return this.offline || this.verifying ? '' : this.accessToken }
  get authorization() {
    if (this.offline || this.verifying) throw new ServerError(0)
    // Jellyfin knows the device from sign-in. The socket uses that same session.
    if (this.token) return `MediaBrowser Token="${this.token}"`
    return `MediaBrowser Client="Bloom", Device="${Client.device}", DeviceId="${this.deviceId}", Version="${VERSION}"`
  }

  url(path, query) {
    const words = []
    for (const key of Object.keys(query || {})) if (query[key] != null && query[key] !== '') words.push(`${key}=${encodeURIComponent(query[key])}`)
    return this.base + path + (words.length ? (path.includes('?') ? '&' : '?') + words.join('&') : '')
  }

  async send(method, path, query, body, wait = 20000) {
    const headers = { Accept: 'application/json', Authorization: this.authorization }
    if (body !== undefined) headers['Content-Type'] = 'application/json'
    // The oldest TVs can't call off a request.
    const stop = window.AbortController ? new AbortController() : null, since = Date.now()
    let answer, text
    const lost = () => {
      // Or it keeps one of the few connections there are, and the next ones wait behind it.
      if (stop) stop.abort()
      return Object.assign(new ServerError(0), { since })
    }
    try { answer = await within(wait, fetch(this.url(path, query), { method, headers, cache: ['/GetUtcTime', '/System/Info/Public', '/Users/Me'].includes(path) ? 'no-store' : 'default', body: body === undefined ? undefined : JSON.stringify(body), signal: stop ? stop.signal : undefined })) } catch (e) { throw lost() }
    if (!answer.ok) {
      const no = new ServerError(answer.status, answer.status === 401 ? 'Your sign-in has expired.' : '')
      if (!no.isAway) this.answers++
      throw no
    }
    try { text = await wordsOf(answer, wait) } catch (e) { throw lost() }
    this.answers++
    if (!text) return null
    try { return JSON.parse(text) } catch (e) { return text }
  }
  /** The answer itself, for what isn't JSON or is more than fits in the usual time. */
  async answer(path, query, wait = 60000) {
    const answer = await within(wait, fetch(this.url(path, query), { headers: { Authorization: this.authorization } }))
    if (!answer.ok) throw new ServerError(answer.status)
    return answer
  }
  get(path, query, wait) { return this.send('GET', path, query, undefined, wait) }
  post(path, body, query) { return this.send('POST', path, query, body) }

  // Signing in

  info(wait) { return this.get('/System/Info/Public', null, wait) }
  signIn(name, password) { return this.post('/Users/AuthenticateByName', { Username: name, Pw: password }) }
  async quickConnectEnabled() {
    try { return String(await this.get('/QuickConnect/Enabled')) === 'true' }
    catch (e) { if (e.status === 404) return false; throw e }
  }
  startQuickConnect() { return this.send(this.isModern ? 'POST' : 'GET', '/QuickConnect/Initiate') }
  quickConnect(secret) { return this.get('/QuickConnect/Connect', { secret }) }
  finishQuickConnect(secret) { return this.post('/Users/AuthenticateWithQuickConnect', { Secret: secret }) }
  signOut() { return this.post('/Sessions/Logout') }
  /** Lets another device in with the code that it shows. */
  approveQuickConnect(code) { return this.send('POST', '/QuickConnect/Authorize', { code, userId: this.user }) }
  async me() {
    const user = await this.get('/Users/Me')
    this.canEditCollections = !!(user.Policy && (user.Policy.EnableCollectionManagement || user.Policy.IsAdministrator))
    return user
  }
  saveConfiguration(configuration) { return this.isModern ? this.post('/Users/Configuration', configuration, { userId: this.user }) : this.post(`/Users/${this.user}/Configuration`, configuration) }
  changePassword(now, next) { const body = { CurrentPw: now, NewPw: next }; return this.isModern ? this.post('/Users/Password', body, { userId: this.user }) : this.post(`/Users/${this.user}/Password`, body) }

  // Watching together

  async syncPlayAccess() {
    const user = await this.get('/Users/Me')
    return (user && user.Policy && user.Policy.SyncPlayAccess) || 'None'
  }
  announce(commands = []) {
    return this.post('/Sessions/Capabilities/Full', {
      PlayableMediaTypes: typeof Audio === 'undefined' ? ['Video'] : ['Video', 'Audio'], SupportsPersistentIdentifier: true, SupportsMediaControl: true, SupportedCommands: commands,
    })
  }
  syncGroups() { return this.get('/SyncPlay/List') }
  syncPlay(action, body) { return this.post(`/SyncPlay/${action}`, body) }
  serverTime() { return this.get('/GetUtcTime', null, 3000) }

  // This account's other devices

  /** Administrators are given everybody's. */
  async sessions() {
    const plain = (id) => (id || '').replace(/-/g, '').toLowerCase()
    return ((await this.get('/Sessions')) || []).filter((x) => plain(x.UserId) === plain(this.user) && x.DeviceId !== this.deviceId)
  }
  steer(id, command) { return this.send('POST', `/Sessions/${id}/Playing/${command}`) }
  /** Whole, and in the order they were asked for. */
  async byId(ids) {
    const { Items } = await this.get('/Items', { userId: this.user, ids: ids.join(','), enableImageTypes: IMAGES, fields: ROW }), plain = (id) => id.replace(/-/g, ''), known = new Map(Items.map((x) => [plain(x.Id), x]))
    return ids.map((id) => known.get(plain(id))).filter(Boolean)
  }

  // Browsing

  async views() { return trimAll((await (this.isModern ? this.get('/UserViews', { userId: this.user }) : this.get(`/Users/${this.user}/Views`))).Items) }
  async resume(mediaTypes = 'Video') {
    const query = { limit: 20, mediaTypes, fields: ROW, enableImageTypes: IMAGES, recursive: true, userId: this.isModern ? this.user : null }
    return trimAll((await this.get(this.isModern ? '/UserItems/Resume' : `/Users/${this.user}/Items/Resume`, query)).Items)
  }
  /** `days` leaves out shows that were last watched longer ago. */
  async nextUp(seriesId, { days, rewatches } = {}) {
    return trimAll((await this.get('/Shows/NextUp', {
      userId: this.user, seriesId, limit: seriesId ? 1 : 20, fields: ROW, enableImageTypes: IMAGES, enableResumable: this.isModern ? false : null, disableFirstEpisode: true,
      nextUpDateCutoff: days ? new Date(Date.now() - days * 86400000).toISOString() : null, enableRewatching: rewatches ? true : null,
    })).Items)
  }
  /** The newest things in a library, watched or not. The server's own list leaves out what's been watched unless someone finds the setting for it. */
  async latest({ Id: parentId, CollectionType: kind }) {
    const known = { movies: ['Movie', 'DateCreated,SortName'], tvshows: ['Series', 'DateLastContentAdded,SortName'] }[kind]
    if (known) return (await this.items({ parentId, includeItemTypes: known[0], recursive: true, sortBy: known[1], sortOrder: 'Descending', limit: 30, fields: ROW, collapseBoxSetItems: false, enableTotalRecordCount: false })).Items
    const list = (isPlayed) => this.get(this.isModern ? '/Items/Latest' : `/Users/${this.user}/Items/Latest`, { parentId, limit: 30, fields: `${ROW},DateCreated,DateLastMediaAdded`, enableImageTypes: IMAGES, isPlayed, userId: this.isModern ? this.user : null })
    // An album or a folder is as new as the last thing in it.
    const [fresh, played] = await Promise.all([list(false), list(true)]), date = (x) => [x.DateCreated || '', x.DateLastMediaAdded || ''].sort()[1]
    const all = fresh.concat(played.filter((x) => !fresh.some((y) => y.Id === x.Id)))
    return trimAll(all.map((item, i) => ({ item, i, date: date(item) })).sort((a, b) => (a.date === b.date ? a.i - b.i : a.date < b.date ? 1 : -1)).slice(0, 30).map((x) => x.item))
  }
  /** A few titles to choose from, other ones each time. The server has an address for this that makes the same choice, but it always looks up everything about each title, which takes it seconds. */
  async suggestions() { return (await this.items({ includeItemTypes: 'Movie,Series', recursive: true, sortBy: 'Random', limit: 24, excludeLocationTypes: 'Virtual', collapseBoxSetItems: false, enableTotalRecordCount: false })).Items }
  async items(query) {
    const fields = Object.assign({ userId: this.user, enableImageTypes: IMAGES, fields: GRID }, query)
    const artists = fields.includeItemTypes === 'MusicArtist'
    if (artists) delete fields.includeItemTypes
    const all = await this.get(artists ? '/Artists' : '/Items', fields)
    return { Items: trimAll(all.Items), TotalRecordCount: all.TotalRecordCount }
  }
  /** A title's page and its player both ask for this at about the same time, so they share one answer. */
  item(id) {
    const known = this.asked.get(id)
    if (known && Date.now() - known.at < 4000) return known.answer
    const answer = this.isModern ? this.get(`/Items/${id}`, { userId: this.user }) : this.get(`/Users/${this.user}/Items/${id}`)
    if (this.asked.size > 20) this.asked.clear()
    this.asked.set(id, { answer, at: Date.now() })
    answer.catch(() => this.asked.delete(id))
    return answer
  }
  /** Something about a title has changed, such as how far it was watched. */
  forget() { this.asked.clear() }
  /** With `missing` there are also those that the server only knows of. */
  async seasons(id, missing) { return trimAll((await this.get(`/Shows/${id}/Seasons`, { userId: this.user, fields: GRID, isMissing: missing ? null : false })).Items) }
  async episodes(id, seasonId, missing) { return trimAll((await this.get(`/Shows/${id}/Episodes`, { userId: this.user, seasonId, fields: 'Overview,PrimaryImageAspectRatio', isMissing: missing ? null : false })).Items) }
  /** The same with those that are missing, also for an account that doesn't want them: the server has them in the season itself. */
  async episodesWithMissing(id, seasonId) {
    const [list, all] = await Promise.all([this.episodes(id, seasonId), this.items({ parentId: seasonId, includeItemTypes: 'Episode', isMissing: true, fields: 'Overview,PrimaryImageAspectRatio', enableTotalRecordCount: false })])
    for (const one of all.Items.filter((x) => x.LocationType === 'Virtual')) {
      const after = list.findIndex((x) => x.ParentIndexNumber === one.ParentIndexNumber && x.IndexNumber > one.IndexNumber)
      list.splice(after < 0 ? list.length : after, 0, one)
    }
    return list
  }
  async similar(id) { return trimAll((await this.get(`/Items/${id}/Similar`, { userId: this.user, limit: 16, fields: GRID })).Items) }
  async collections(id) {
    if (!this.isModern) return []
    return trimAll((await this.get(`/Items/${id}/Collections`, { userId: this.user })).Items)
  }
  async extras(id, kind = 'SpecialFeatures') {
    const list = await (this.isModern ? this.get(`/Items/${id}/${kind}`, { userId: this.user }) : this.get(`/Users/${this.user}/Items/${id}/${kind}`))
    return trimAll(Array.isArray(list) ? list : list.Items)
  }
  async genres(parentId, types) { return (await this.get('/Genres', { userId: this.user, parentId, includeItemTypes: types, sortBy: 'SortName', enableTotalRecordCount: false })).Items }
  async people(searchTerm) { return trimAll((await this.get('/Persons', { userId: this.user, searchTerm, limit: 12 })).Items) }
  async channels() { return trimAll((await this.get('/LiveTv/Channels', { userId: this.user, addCurrentProgram: true, enableFavoriteSorting: true, fields: 'PrimaryImageAspectRatio,ChannelInfo', enableUserData: true })).Items) }
  async recordings() { return trimAll((await this.get('/LiveTv/Recordings', { userId: this.user, isInProgress: true, fields: ROW, enableImageTypes: IMAGES })).Items) }
  /** What's shown before a film, and the address of the music that goes with a title. */
  async intros(id) { return (await (this.isModern ? this.get(`/Items/${id}/Intros`, { userId: this.user }) : this.get(`/Users/${this.user}/Items/${id}/Intros`))).Items || [] }
  async theme(id) {
    const { ThemeSongsResult: found } = await this.get(`/Items/${id}/ThemeMedia`, { userId: this.user, inheritFromParent: true }), song = found && found.Items && found.Items[0]
    return song ? this.url(`/Audio/${song.Id}/stream`, { static: true, ApiKey: this.token }) : null
  }
  async remoteImages(id) { return (await this.get(`/Items/${id}/RemoteImages`, null, 40000)).Images || [] }

  // Marks

  setPlayed(id, on) { this.forget(); return this.isModern ? this.send(on ? 'POST' : 'DELETE', `/UserPlayedItems/${id}`, { userId: this.user }) : this.send(on ? 'POST' : 'DELETE', `/Users/${this.user}/PlayedItems/${id}`) }
  setFavorite(id, on) { this.forget(); return this.isModern ? this.send(on ? 'POST' : 'DELETE', `/UserFavoriteItems/${id}`, { userId: this.user }) : this.send(on ? 'POST' : 'DELETE', `/Users/${this.user}/FavoriteItems/${id}`) }

  /** Where to carry on from, in ticks. Setting it to the start takes the title out of what's being watched and changes nothing else. */
  setPosition(id, ticks) {
    this.forget()
    if (this.isModern) return this.post(`/UserItems/${id}/UserData`, { PlaybackPositionTicks: ticks }, { userId: this.user })
    return this.send('DELETE', `/Users/${this.user}/PlayingItems/${id}`, { positionTicks: ticks })
  }

  // Things kept with the account. See `remembered.js`.

  async memory() {
    const { CustomPrefs: kept } = await this.get('/DisplayPreferences/bloom', { userId: this.user, client: 'Bloom' })
    try { return JSON.parse(kept.bloom) } catch (e) { return null }
  }
  saveMemory(memory) { return this.post('/DisplayPreferences/bloom', { Client: 'Bloom', CustomPrefs: { bloom: JSON.stringify(memory) } }, { userId: this.user, client: 'Bloom' }) }

  async settings() {
    const { CustomPrefs } = await this.get('/DisplayPreferences/bloomsettings', { userId: this.user, client: 'Bloom' })
    return CustomPrefs && CustomPrefs.bloom != null ? JSON.parse(CustomPrefs.bloom) : {}
  }
  saveSettings(settings) { return this.post('/DisplayPreferences/bloomsettings', { Client: 'Bloom', CustomPrefs: { bloom: JSON.stringify(settings) } }, { userId: this.user, client: 'Bloom' }) }

  // Playing

  /** Whether the TV is on the server's own network. */
  async isAtHome() { const { IsLocal, IsInNetwork } = await this.get('/System/Endpoint'); return !!(IsLocal || IsInNetwork) }
  /** Megabits per second, going by one download. */
  async measureSpeed(size) {
    const from = Date.now(), answer = await within(60000, fetch(this.url('/Playback/BitrateTest', { size }), { headers: { Authorization: this.authorization }, cache: 'no-store' }))
    if (!answer.ok) throw new ServerError(answer.status)
    const { byteLength } = await within(60000, answer.arrayBuffer())
    return byteLength * 8 / Math.max(1, Date.now() - from) / 1000
  }
  playbackInfo(id, body) { return this.post(`/Items/${id}/PlaybackInfo`, body, { userId: this.user }) }

  async segments(id) {
    const quiet = async (path) => { try { return await this.get(path) } catch (e) { return null } }
    if (isAtLeast(this.version, '10.10')) {
      const found = await quiet(`/MediaSegments/${id}`)
      return ((found && found.Items) || []).map((s) => ({ type: s.Type, start: s.StartTicks / TICKS, end: s.EndTicks / TICKS }))
    }
    // Before 10.10 only the Intro Skipper plugin knew, and its first versions only knew intros.
    const both = await quiet(`/Episode/${id}/IntroSkipperSegments`)
    const list = both ? [[both.Introduction, 'Intro'], [both.Credits, 'Outro']] : [[await quiet(`/Episode/${id}/IntroTimestamps/v1`), 'Intro']]
    return list.filter(([s]) => s && s.Valid && s.IntroEnd > s.IntroStart).map(([s, type]) => ({ type, start: s.IntroStart, end: s.IntroEnd }))
  }

  /** The server makes each size when it's first asked for, which takes it much longer than sending it. Without a width it's the original. */
  image(id, kind, tag, width, index) {
    // JPEG is the quickest for it to make. Logos and a channel's sign can be see-through.
    const format = kind === 'Logo' ? 'Webp' : kind === 'Sign' ? null : 'Jpg'
    return this.url(`/Items/${id}/Images/${kind === 'Sign' ? 'Primary' : kind}${index == null ? '' : `/${index}`}`, width ? { tag, quality: kind === 'Logo' ? 100 : 90, maxWidth: width, format } : { tag })
  }
}
Client.device = deviceName()
