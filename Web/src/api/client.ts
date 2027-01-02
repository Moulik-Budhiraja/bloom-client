import { deviceName, ownDevice, version } from '../state/device'
import { sameId } from '../state/remote'
import { TICKS, type AuthResult, type BrandingInfo, type Filters, type Item, type ItemsResult, type Lyrics, type MediaSource, type PlaybackInfo, type PublicInfo, type QuickConnectResult, type RecordingTimer, type RemoteImage, type RemoteSession, type RemoteSubtitle, type Segment, type SyncGroup, type ThemeMedia, type User, type UserConfiguration } from './types'

export type Query = Record<string, string | number | boolean | null | undefined>
export type ImageKind = 'Primary' | 'Backdrop' | 'Thumb' | 'Logo'

export class ServerError extends Error {
  constructor(public kind: 'unreachable' | 'unauthorized' | 'refused' | 'badReply', message: string, public status = 0) { super(message) }
}
const unreachable = () => new ServerError('unreachable', "Can't reach the server.")

export const ROW_FIELDS = 'PrimaryImageAspectRatio,Overview,ChildCount'
export const GRID_FIELDS = 'PrimaryImageAspectRatio,SortName,ChildCount'
const IMAGE_TYPES = 'Primary,Backdrop,Thumb,Logo'

export function withQuery(path: string, query: Query): string {
  const parts = Object.entries(query).filter(([, value]) => value != null).map(([name, value]) => `${name}=${encodeURIComponent(String(value))}`)
  return parts.length ? path + (path.includes('?') ? '&' : '?') + parts.join('&') : path
}

interface Timestamps { Valid?: boolean; IntroStart?: number; IntroEnd?: number }
function segment(found: Timestamps | undefined, type: string): Segment[] {
  if (!found?.Valid) return []
  const { IntroStart: start, IntroEnd: end } = found
  if (typeof start !== 'number' || typeof end !== 'number' || !(end > start && start >= 0)) return []
  return [{ Id: type, Type: type, StartTicks: Math.trunc(start * TICKS), EndTicks: Math.trunc(end * TICKS) }]
}

/** One sign-in at one address. An empty base keeps the URLs of the server hosting Bloom relative. */
export class Client {
  /** Told when the server doesn't take a sign-in anymore. */
  static onRefused = (_client: Client) => {}

  static onUnreachable = (_client: Client) => {}

  constructor(readonly token: string | null = null, readonly userId = '', readonly deviceId = ownDevice(), readonly base = '', readonly accountKey = userId) {}

  /** Use current endpoints until the server identifies itself. Jellyfin moved user routes in 10.9. */
  serverVersion?: string
  private before(minor: number) {
    const parts = /^(\d+)\.(\d+)/.exec(this.serverVersion ?? '')
    return !!parts && (+parts[1] < 10 || (+parts[1] === 10 && +parts[2] < minor))
  }
  get legacy() { return this.before(9) }
  private get userPath() { return `/Users/${this.userId}` }
  private userGet<T>(path: string, legacy = path, query: Query = {}) {
    return this.legacy ? this.get<T>(this.userPath + legacy, query) : this.get<T>(path, { userId: this.userId, ...query })
  }

  /** Jellyfin can include the reverse proxy's path in its answer. */
  playbackUrl(path: string) {
    const base = new URL(this.base || location.origin)
    const prefix = base.pathname === '/' ? '' : base.pathname
    const url = new URL(path, base.origin + prefix + '/')
    if (url.origin !== base.origin) throw new Error('The stream belongs to another server.')
    if (prefix && !url.pathname.startsWith(prefix + '/')) url.pathname = prefix + url.pathname
    return this.base ? url.href : url.pathname + url.search + url.hash
  }

  get authorization() {
    // The server knows which app and device a sign-in belongs to. A browser can't say it when it opens the live connection, so any other name here would make two sessions, and remote control and SyncPlay would talk to the wrong one.
    if (this.token) return `MediaBrowser Token="${this.token}"`
    return `MediaBrowser Client="Bloom", Device="${deviceName}", DeviceId="${this.deviceId}", Version="${version}"`
  }

  /** For what a browser loads by itself, where no header can go along. */
  mediaUrl(path: string, query: Query = {}) { return withQuery(this.base + path, { ...query, ApiKey: this.token }) }

  async send(method: string, path: string, query: Query = {}, body?: unknown, signal?: AbortSignal, seconds = 20, range?: string): Promise<Response> {
    if (this.userId && !this.token) throw unreachable()
    const late = new AbortController(), timer = setTimeout(() => late.abort(), seconds * 1000)
    const stop = () => late.abort()
    signal?.addEventListener('abort', stop)
    try {
      const headers: Record<string, string> = { Authorization: this.authorization, Accept: 'application/json' }
      if (range) headers.Range = range
      if (body !== undefined) headers['Content-Type'] = 'application/json'
      let response: Response
      try {
        response = await fetch(withQuery(this.base + path, query), { method, headers, redirect: this.base ? 'error' : 'follow', body: body === undefined ? undefined : typeof body === 'string' ? body : JSON.stringify(body), signal: late.signal, credentials: 'omit', cache: range || ['/GetUtcTime', '/System/Info/Public', '/Users/Me'].includes(path) ? 'no-store' : 'default' })
      } catch (error) {
        if (signal?.aborted) throw error
        Client.onUnreachable(this)
        throw unreachable()
      }
      if (response.ok) return response
      if (response.status === 401 && this.token) Client.onRefused(this)
      if (response.status === 401) throw new ServerError('unauthorized', 'Your sign-in has expired.', 401)
      // What stands in front of the server answers for it while it's off.
      if ([502, 503, 504].includes(response.status)) { Client.onUnreachable(this); throw unreachable() }
      const isText = response.headers.get('Content-Type')?.includes('text/plain')
      const text = isText ? (await response.text()).slice(0, 200) : ''
      throw new ServerError('refused', text || `The server returned error ${response.status}.`, response.status)
    } finally {
      clearTimeout(timer)
      signal?.removeEventListener('abort', stop)
    }
  }

  private async read<T>(response: Promise<Response>): Promise<T> {
    const answer = await response
    try { return await answer.json() as T } catch { throw new ServerError('badReply', "The server sent a reply Bloom can't read.") }
  }
  get<T>(path: string, query?: Query, signal?: AbortSignal) { return this.read<T>(this.send('GET', path, query, undefined, signal)) }
  async post(path: string, query?: Query, body?: unknown) { await this.send('POST', path, query, body) }
  ask<T>(path: string, query?: Query, body?: unknown) { return this.read<T>(this.send('POST', path, query, body)) }
  async remove(path: string, query?: Query) { await this.send('DELETE', path, query) }

  // MARK: Signing in

  publicInfo() { return this.get<PublicInfo>('/System/Info/Public') }
  publicUsers() { return this.get<User[]>('/Users/Public') }
  branding() { return this.get<BrandingInfo>('/Branding/Configuration') }
  signIn(name: string, password: string) { return this.ask<AuthResult>('/Users/AuthenticateByName', {}, { Username: name, Pw: password }) }
  quickConnectEnabled() { return this.get<boolean>('/QuickConnect/Enabled').catch(() => false) }
  startQuickConnect() { return this.read<QuickConnectResult>(this.send(this.legacy ? 'GET' : 'POST', '/QuickConnect/Initiate')) }
  quickConnectState(secret: string) { return this.get<QuickConnectResult>('/QuickConnect/Connect', { secret }) }
  signInWithSecret(secret: string) { return this.ask<AuthResult>('/Users/AuthenticateWithQuickConnect', {}, { Secret: secret }) }
  /** Lets another device in with the code that it shows. */
  approveQuickConnect(code: string) { return this.post('/QuickConnect/Authorize', { code, userId: this.userId }) }
  me() { return this.get<User>('/Users/Me') }
  signOut() { return this.post('/Sessions/Logout') }
  saveConfiguration(configuration: UserConfiguration) { return this.legacy ? this.post(this.userPath + '/Configuration', {}, configuration) : this.post('/Users/Configuration', { userId: this.userId }, configuration) }
  changePassword(current: string, next: string) { return this.post('/Users/Password', { userId: this.userId }, { CurrentPw: current, NewPw: next }) }

  // MARK: Browsing

  private async list(path: string, query: Query = {}, signal?: AbortSignal) { return (await this.get<ItemsResult>(path, { userId: this.userId, ...query }, signal)).Items ?? [] }

  async views() { return (await this.userGet<ItemsResult>('/UserViews', '/Views')).Items ?? [] }
  async resume(mediaType = 'Video', limit = 20) { return (await this.userGet<ItemsResult>('/UserItems/Resume', '/Items/Resume', { limit, mediaTypes: mediaType, fields: ROW_FIELDS, enableImageTypes: IMAGE_TYPES, recursive: true })).Items ?? [] }

  nextUp({ series, limit = 20, days, rewatching }: { series?: string; limit?: number; days?: number; rewatching?: boolean } = {}) {
    return this.list('/Shows/NextUp', {
      seriesId: series, limit, fields: series ? ROW_FIELDS + ',MediaSources' : ROW_FIELDS, enableImageTypes: IMAGE_TYPES, nextUpDateCutoff: days ? new Date(Date.now() - days * 86400e3).toISOString() : undefined,
      enableRewatching: rewatching || undefined, enableResumable: this.legacy ? undefined : false, disableFirstEpisode: true,
    })
  }

  /** The newest things in a library, watched or not. The server's own list leaves out what's been watched unless someone finds the setting for it. */
  async latest(library: Item, limit = 30): Promise<Item[]> {
    const own = ({ movies: ['Movie', 'DateCreated,SortName'], tvshows: ['Series', 'DateLastContentAdded,SortName'] } as Record<string, string[]>)[library.CollectionType ?? '']
    if (own) {
      return (await this.items({ parentId: library.Id, includeItemTypes: own[0], recursive: true, sortBy: own[1], sortOrder: 'Descending', limit, fields: ROW_FIELDS, collapseBoxSetItems: false, enableTotalRecordCount: false })).Items
    }
    const list = (isPlayed: boolean) => this.userGet<Item[]>('/Items/Latest', '/Items/Latest', { parentId: library.Id, limit, fields: `${ROW_FIELDS},DateCreated,DateLastMediaAdded${library.CollectionType === 'books' ? ',People' : ''}`, enableImageTypes: IMAGE_TYPES, isPlayed })
    const [fresh, played] = await Promise.all([list(false), list(true)])
    return newest([...fresh, ...played], limit)
  }

  items(query: Query, signal?: AbortSignal) { return this.get<ItemsResult>('/Items', { userId: this.userId, enableImageTypes: IMAGE_TYPES, fields: GRID_FIELDS, ...query }, signal) }
  /** Finds items by their IDs. An address has room for about a hundred, so more are asked for in parts. What was found before a part failed is in `known` too. */
  async byId(ids: string[], known = new Map<string, Item>()) {
    const parts: string[][] = []
    for (let i = 0; i < ids.length; i += 100) parts.push(ids.slice(i, i + 100))
    const ask = async (): Promise<void> => { for (let part = parts.shift(); part; part = parts.shift()) for (const one of (await this.items({ ids: part.join() })).Items) known.set(one.Id, one) }
    const failed = (await Promise.allSettled([1, 2, 3, 4].map(ask))).find((one) => one.status === 'rejected')
    if (failed) throw failed.reason
    return known
  }
  item(id: string) { return this.userGet<Item>(`/Items/${id}`) }
  suggestions(types: string, limit = 30) { return this.list('/Items/Suggestions', { type: types, limit }) }
  similar(item: Item, limit = 16) { return this.list(`/Items/${item.Id}/Similar`, { limit, fields: GRID_FIELDS }) }

  private async more(id: string, kind: string): Promise<Item[]> {
    // Trailers and extras come as a bare list, intros as a result.
    const found = await this.userGet<Item[] | ItemsResult>(`/Items/${id}/${kind}`)
    return Array.isArray(found) ? found : found.Items
  }
  extras(id: string) { return this.more(id, 'SpecialFeatures') }
  trailers(id: string) { return this.more(id, 'LocalTrailers') }
  intros(id: string) { return this.more(id, 'Intros') }
  additionalParts(id: string) { return this.list(`/Videos/${id}/AdditionalParts`) }
  collectionsWith(id: string) { return this.legacy ? Promise.resolve<Item[]>([]) : this.list(`/Items/${id}/Collections`) }
  themeMedia(id: string) { return this.get<ThemeMedia>(`/Items/${id}/ThemeMedia`, { userId: this.userId, inheritFromParent: true }) }
  seasons(series: string, missing = false) { return this.list(`/Shows/${series}/Seasons`, { fields: GRID_FIELDS, isMissing: missing ? undefined : false }) }
  episodes(series: string, season?: string, missing = false) { return this.list(`/Shows/${series}/Episodes`, { seasonId: season, fields: 'Overview,PrimaryImageAspectRatio,Chapters,MediaSources', isMissing: missing ? undefined : false }) }
  filters(parentId?: string, includeItemTypes?: string) { return this.get<Filters>('/Items/Filters', { userId: this.userId, parentId, includeItemTypes }) }
  genres(parentId?: string, includeItemTypes?: string) { return this.list(this.legacy && (includeItemTypes?.includes('Music') || includeItemTypes === 'Audio') ? '/MusicGenres' : '/Genres', { parentId, includeItemTypes, sortBy: 'SortName', enableTotalRecordCount: false }) }

  /** Genres with the cover of an album from each, because most have no picture of their own. */
  async musicGenres(parentId?: string): Promise<Item[]> {
    const [genres, albums] = await Promise.all([
      this.genres(parentId, 'MusicAlbum'),
      this.items({ parentId, recursive: true, includeItemTypes: 'MusicAlbum', imageTypes: 'Primary', fields: 'Genres', limit: 2000, enableTotalRecordCount: false }).then((found) => found.Items, () => [] as Item[]),
    ])
    const covers = new Map<string, Item[]>(), used = new Set<string>()
    for (const album of albums) for (const genre of album.Genres ?? []) covers.set(genre.toLowerCase(), [...covers.get(genre.toLowerCase()) ?? [], album])
    return genres.map((genre) => {
      const choices = covers.get((genre.Name ?? '').toLowerCase()) ?? [], album = choices.find((one) => !used.has(one.Id)) ?? choices[0], tag = album?.ImageTags?.Primary
      if (!tag) return genre
      used.add(album.Id)
      return { ...genre, ImageTags: undefined, ParentPrimaryImageItemId: album.Id, ParentPrimaryImageTag: tag }
    })
  }

  artists(parentId: string | undefined, albumArtistsOnly: boolean, query: Query = {}, signal?: AbortSignal) { return this.get<ItemsResult>(albumArtistsOnly ? '/Artists/AlbumArtists' : '/Artists', { userId: this.userId, parentId, sortBy: 'SortName', fields: GRID_FIELDS, ...query }, signal) }
  people(words: string, limit = 12, signal?: AbortSignal) { return this.list('/Persons', { searchTerm: words, limit }, signal) }
  playlistItems(id: string) { return this.list(`/Playlists/${id}/Items`, { fields: 'PrimaryImageAspectRatio' }) }
  instantMix(item: Item, limit = 200) { return this.list(`/Items/${item.Id}/InstantMix`, { limit, fields: 'PrimaryImageAspectRatio' }) }

  // MARK: Changing items

  async setPlayed(played: boolean, id: string) { await this.send(played ? 'POST' : 'DELETE', this.legacy ? `${this.userPath}/PlayedItems/${id}` : `/UserPlayedItems/${id}`, this.legacy ? {} : { userId: this.userId }) }
  async setFavorite(favorite: boolean, id: string) { await this.send(favorite ? 'POST' : 'DELETE', this.legacy ? `${this.userPath}/FavoriteItems/${id}` : `/UserFavoriteItems/${id}`, this.legacy ? {} : { userId: this.userId }) }
  /** Where to carry on from. Setting it to the start takes the item out of what's being watched and changes nothing else. */
  setPosition(ticks: number, id: string) { return this.legacy ? this.remove(`${this.userPath}/PlayingItems/${id}`, { positionTicks: ticks }) : this.post(`/UserItems/${id}/UserData`, { userId: this.userId }, { PlaybackPositionTicks: ticks }) }
  delete(id: string) { return this.remove(`/Items/${id}`) }
  createPlaylist(name: string, ids: string[], mediaType: string) { return this.ask<{ Id: string }>('/Playlists', {}, { Name: name, Ids: ids, UserId: this.userId, MediaType: mediaType }) }
  addToPlaylist(playlist: string, ids: string[]) { return this.post(`/Playlists/${playlist}/Items`, { ids: ids.join(), userId: this.userId }) }
  removeFromPlaylist(playlist: string, entries: string[]) { return this.remove(`/Playlists/${playlist}/Items`, { entryIds: entries.join() }) }
  movePlaylistItem(playlist: string, entry: string, to: number) { return this.post(`/Playlists/${playlist}/Items/${entry}/Move/${to}`) }
  createCollection(name: string, ids: string[]) { return this.ask<{ Id: string }>('/Collections', { name, ids: ids.join() }) }
  addToCollection(collection: string, ids: string[]) { return this.post(`/Collections/${collection}/Items`, { ids: ids.join() }) }
  removeFromCollection(collection: string, ids: string[]) { return this.remove(`/Collections/${collection}/Items`, { ids: ids.join() }) }

  // MARK: Playing

  playbackInfo(id: string, body: unknown, signal?: AbortSignal) { return this.read<PlaybackInfo>(this.send('POST', `/Items/${id}/PlaybackInfo`, { userId: this.userId }, body, signal, 60)) }
  async segments(id: string): Promise<Segment[]> {
    try {
      if (!this.before(10)) return (await this.get<{ Items: Segment[] }>(`/MediaSegments/${id}`)).Items ?? []
      // Before 10.10 the Intro Skipper plugin supplied these. Older editions only knew intros.
      try {
        const pair = await this.get<{ Introduction?: Timestamps; Credits?: Timestamps }>(`/Episode/${id}/IntroSkipperSegments`)
        return [...segment(pair.Introduction, 'Intro'), ...segment(pair.Credits, 'Outro')]
      } catch (error) {
        if (!(error instanceof ServerError && error.status === 404)) throw error
        return segment(await this.get<Timestamps>(`/Episode/${id}/IntroTimestamps/v1`), 'Intro')
      }
    } catch { return [] }
  }
  lyrics(id: string) { return this.get<Lyrics>(`/Audio/${id}/Lyrics`) }
  searchSubtitles(id: string, language: string) { return this.get<RemoteSubtitle[]>(`/Items/${id}/RemoteSearch/Subtitles/${language}`) }
  downloadSubtitle(subtitle: string, id: string) { return this.post(`/Items/${id}/RemoteSearch/Subtitles/${encodeURIComponent(subtitle)}`) }
  /** Whether this browser is on the server's own network. */
  isAtHome() { return this.get<{ IsLocal?: boolean; IsInNetwork?: boolean }>('/System/Endpoint').then((found) => !!(found.IsLocal || found.IsInNetwork)) }
  /** Megabits per second, measured with one download from the server. */
  async measureSpeed(size = 4_000_000) {
    const start = performance.now(), data = await (await this.send('GET', '/Playback/BitrateTest', { size })).arrayBuffer()
    return data.byteLength * 8 / Math.max(1, performance.now() - start) / 1000
  }

  // MARK: Live TV

  channels(favorites = false) { return this.list('/LiveTv/Channels', { addCurrentProgram: true, enableFavoriteSorting: true, isFavorite: favorites || undefined, fields: 'PrimaryImageAspectRatio,ChannelInfo', enableUserData: true }) }
  async guide(channels: string[], from: Date, to: Date) {
    return (await this.ask<ItemsResult>('/LiveTv/Programs', {}, { ChannelIds: channels, UserId: this.userId, MinEndDate: from.toISOString(), MaxStartDate: to.toISOString(), SortBy: ['StartDate'], EnableTotalRecordCount: false, EnableImages: true, ImageTypeLimit: 1 })).Items
  }
  programs(query: Query) { return this.list('/LiveTv/Programs', { limit: 24, enableTotalRecordCount: false, fields: 'ChannelInfo,Overview,PrimaryImageAspectRatio', ...query }) }
  recordings(inProgress?: boolean) { return this.list('/LiveTv/Recordings', { isInProgress: inProgress, fields: 'PrimaryImageAspectRatio,Overview,CanDelete,DateCreated' }) }
  async timers() { return (await this.get<{ Items: RecordingTimer[] }>('/LiveTv/Timers')).Items }
  async seriesTimers() { return (await this.get<{ Items: RecordingTimer[] }>('/LiveTv/SeriesTimers')).Items }
  /** Records one program, or every episode of it. */
  async record(program: string, series: boolean) {
    const usual = await (await this.send('GET', '/LiveTv/Timers/Defaults', { programId: program })).text()
    await this.post(series ? '/LiveTv/SeriesTimers' : '/LiveTv/Timers', {}, usual)
  }
  cancelTimer(id: string) { return this.remove(`/LiveTv/Timers/${id}`) }
  cancelSeriesTimer(id: string) { return this.remove(`/LiveTv/SeriesTimers/${id}`) }

  // MARK: Other devices

  /** This account's other devices. An administrator is told about everybody's, and nobody else's are any of ours. */
  async sessions() {
    const all = await this.get<RemoteSession[]>('/Sessions')
    return all.filter((one) => one.DeviceId !== this.deviceId && sameId(one.UserId, this.userId))
  }
  playOn(session: string, ids: string[], startTicks = 0) { return this.post(`/Sessions/${session}/Playing`, { playCommand: 'PlayNow', itemIds: ids.join(), startPositionTicks: Math.round(startTicks) }) }
  sendPlaystate(command: string, session: string, seconds?: number) { return this.post(`/Sessions/${session}/Playing/${command}`, { seekPositionTicks: seconds == null ? undefined : Math.round(seconds * TICKS) }) }
  sendCommand(name: string, session: string, values: Record<string, string> = {}) { return this.post(`/Sessions/${session}/Command`, {}, { Name: name, Arguments: values }) }
  /** Tells the server what this browser can be asked to do from another device. */
  announce() {
    return this.post('/Sessions/Capabilities/Full', {}, {
      PlayableMediaTypes: ['Video', 'Audio', 'Photo', 'Book'], SupportsMediaControl: true, SupportsPersistentIdentifier: true,
      SupportedCommands: ['VolumeUp', 'VolumeDown', 'Mute', 'Unmute', 'ToggleMute', 'SetVolume', 'SetAudioStreamIndex', 'SetSubtitleStreamIndex', 'DisplayContent', 'GoHome', 'GoToSearch', 'DisplayMessage', 'SetRepeatMode', 'SetShuffleQueue', 'PlayNext', 'PlayState', 'ToggleFullscreen', 'PlayMediaSource'],
    })
  }

  // MARK: Watching together

  syncGroups() { return this.get<SyncGroup[]>('/SyncPlay/List') }
  syncPlay(action: string, body?: unknown) { return this.post(`/SyncPlay/${action}`, {}, body) }

  // MARK: Pictures and files

  imageUrl(id: string, kind: ImageKind, tag: string | undefined, width: number) { return withQuery(this.base + `/Items/${id}/Images/${kind}${kind === 'Backdrop' ? '/0' : ''}`, { maxWidth: width, quality: kind === 'Logo' ? 100 : 90, tag }) }
  chapterUrl(id: string, index: number, tag: string | undefined, width: number) { return withQuery(this.base + `/Items/${id}/Images/Chapter/${index}`, { maxWidth: width, quality: 90, tag }) }
  async remoteImages(id: string) { return (await this.get<{ Images?: RemoteImage[] }>(`/Items/${id}/RemoteImages`)).Images ?? [] }
  userImageUrl(user: User) {
    if (!user.PrimaryImageTag) return null
    return this.legacy ? withQuery(this.base + `/Users/${user.Id}/Images/Primary`, { tag: user.PrimaryImageTag, width: 128, quality: 90 })
      : withQuery(this.base + '/UserImage', { userId: user.Id, tag: user.PrimaryImageTag })
  }
  downloadUrl(id: string) { return this.mediaUrl(`/Items/${id}/Download`) }
  /** A link that works by itself, for opening the file in another app. */
  streamUrl(item: Item, isAudio: boolean, source?: MediaSource) { return new URL(this.mediaUrl(`/${isAudio ? 'Audio' : 'Videos'}/${item.Id}/stream`, { static: true, mediaSourceId: source?.Id }), location.origin).href }

  // MARK: What Bloom keeps with the account

  preferences(shelf = 'bloom') { return this.get<{ CustomPrefs?: Record<string, string>; [other: string]: unknown }>('/DisplayPreferences/' + shelf, { userId: this.userId, client: 'Bloom' }) }
  savePreferences(all: unknown, shelf = 'bloom') { return this.post('/DisplayPreferences/' + shelf, { userId: this.userId, client: 'Bloom' }, all) }
}

/** One list out of several, with the newest first. An album or a folder is as new as the last thing in it. */
export function newest(items: Item[], limit: number): Item[] {
  const when = (item: Item) => (item.DateCreated ?? '') > (item.DateLastMediaAdded ?? '') ? item.DateCreated ?? '' : item.DateLastMediaAdded ?? ''
  const seen = new Set<string>()
  const all = items.filter((item) => !seen.has(item.Id) && seen.add(item.Id))
  return all.sort((a, b) => (when(a) < when(b) ? 1 : when(a) > when(b) ? -1 : 0)).slice(0, limit)
}
