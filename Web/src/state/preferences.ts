import { computed, signal } from '@preact/signals'
import type { Client, Query } from '../api/client'
import { SUBTITLE_FONTS } from '../player/subtitle-style'
import { client } from './accounts'
import { canHover } from './device'
import { read, write } from './storage'

export type SegmentAction = 'ask' | 'skip' | 'ignore'
export const SEGMENT_ACTIONS: [SegmentAction, string][] = [['ask', 'Show button'], ['skip', 'Skip'], ['ignore', 'Play']]

export type HomeSection = 'continueWatching' | 'recordings' | 'latest' | 'resumeAudio' | 'liveTV'
export const HOME_SECTIONS: Record<HomeSection, string> = {
  continueWatching: 'Continue watching and next up', recordings: 'Recording now', latest: 'Recently added', resumeAudio: 'Continue listening', liveTV: 'On now',
}

/** What each setting is until someone changes it. */
export const usual = {
  showBackdropMusic: false,
  backdropMusicVolume: 40,

  // Look. Percentages of the usual size.
  cardSize: 100,
  textSize: 100,
  showsNames: true,
  showsWatchedMarks: true,
  showsLogos: true,

  // Home
  homeSections: ['continueWatching', 'recordings', 'latest', 'resumeAudio', 'liveTV'] as HomeSection[],
  nextUpDays: 365,
  nextUpRewatching: false,
  /** Libraries that aren't in the bar, as "account/library". */
  hiddenLibraries: [] as string[],
  /** The library each account looked at last. */
  lastLibrary: {} as Record<string, string>,

  // Playback. Bits per second and lines, where 0 is as good as the file is.
  homeBitrate: 0,
  awayBitrate: 0,
  musicBitrate: 0,
  maxHeight: 0,
  hdr: 'automatic' as 'automatic' | 'off',
  playNext: true,
  stillWatchingAfter: 3,
  cinemaMode: false,
  openFullScreen: false,
  skipBack: 10,
  skipForward: 30,
  resumeRewind: 0,
  speed: 1,
  /** How long the player's controls stay after the last touch or movement. */
  controlsSeconds: canHover ? 3 : 4,
  /** How fast the video plays while a finger is held on it. 0 for not at all. */
  holdSpeed: 2,
  slidesLevels: true,
  rememberSpeed: false,
  showsRemainingTime: false,
  segmentActions: { Intro: 'ask', Outro: 'ask', Recap: 'ask', Preview: 'ask', Commercial: 'ask' } as Record<string, SegmentAction>,

  // Audio
  audioChannels: 0,
  normalization: 'off' as 'off' | 'track' | 'album',
  volume: 100,
  muted: false,

  // Subtitles
  subtitleFont: '',
  subtitleSize: 100,
  subtitleBold: false,
  subtitleColor: '#FFFFFF',
  subtitleOpacity: 100,
  subtitleOutline: true,
  subtitleBackground: 0,
  subtitlePosition: 0,
  subtitleOverrideStyled: false,
  burnInSubtitles: false,
}
export type Settings = typeof usual

/** Anything a saved copy doesn't have is as usual, so new settings don't reset old ones. */
function merged(saved: Partial<Settings> | null): Settings {
  const all: any = { ...usual }
  for (const [name, value] of Object.entries(saved ?? {})) if (Object.hasOwn(usual, name) && typeof value === typeof (usual as any)[name]) all[name] = value
  if (!Array.isArray(all.hiddenLibraries) || all.hiddenLibraries.some((id: unknown) => typeof id !== 'string')) all.hiddenLibraries = []
  all.segmentActions = { ...usual.segmentActions, ...saved?.segmentActions }
  return all
}

export const settings = signal<Settings>(merged(read('settings')))

// MARK: Settings kept with the account

interface Entry { value: string; updated: number }
type Shared = Record<string, Entry>
interface Saved { shared: Shared; local: Record<string, string> }
const localSettings = signal<Record<string, string>>({})
export const isLocal = (key: string) => Object.hasOwn(localSettings.value, key)

interface Connection { client: Client; sending?: Promise<void>; edited?: boolean }
let active: Connection | null = null
const owner = () => active?.client.accountKey
const storageKey = () => `settings/${owner()}`
function saved(): Saved {
  const cache = read<Saved>(storageKey())
  return { shared: cache?.shared ?? {}, local: cache?.local ?? {} }
}
const deviceKeys = ['volume', 'muted', 'speed', 'lastLibrary']
const deviceValues = (edit: Partial<Settings>) => Object.fromEntries(Object.entries(edit).filter(([key]) => deviceKeys.includes(key)))
const library = 'hiddenLibraries.', segment = 'segmentActions.'

/** A change to a single library or kind of segment shouldn't affect any of the others. */
function valuesOf(edit: Partial<Settings>, before?: Settings) {
  const values: Record<string, string> = {}
  for (const [key, value] of Object.entries(edit)) {
    if (deviceKeys.includes(key)) continue
    if (key === 'hiddenLibraries') {
      const hidden = new Set(edit.hiddenLibraries), was = new Set(before?.hiddenLibraries)
      for (const id of new Set([...was, ...hidden])) {
        if (id.startsWith(owner() + '/') && hidden.has(id) !== was.has(id)) values[library + id.slice(id.indexOf('/') + 1)] = JSON.stringify(hidden.has(id))
      }
    } else if (key === 'segmentActions') {
      for (const [kind, action] of Object.entries(edit.segmentActions!)) if (action !== before?.segmentActions[kind]) values[segment + kind] = JSON.stringify(action)
    } else if (!before || JSON.stringify(value) !== JSON.stringify(before[key as keyof Settings])) values[key] = JSON.stringify(value)
  }
  return values
}

export const VIDEO_MBPS = [120, 80, 60, 40, 20, 10, 6, 5, 3, 1.5]
const rates = [0, ...VIDEO_MBPS.map((mbps) => mbps * 1e6)]
const choices: Partial<Record<keyof Settings, number[]>> = {
  homeBitrate: rates, awayBitrate: rates, musicBitrate: [0, 320000, 192000, 128000], maxHeight: [0, 2160, 1080, 720], nextUpDays: [30, 90, 365, 36500],
  backdropMusicVolume: [20, 40, 75], controlsSeconds: [2, 3, 4, 6, 10], holdSpeed: [0, 1.5, 2, 3], stillWatchingAfter: [0, 2, 3, 5], audioChannels: [0, 2, 6],
  skipBack: [5, 10, 15, 30], skipForward: [5, 10, 15, 30, 60], resumeRewind: [0, 5, 10, 20],
}
export const SUBTITLE_SIZES = [30, 300] as const, SUBTITLE_HEIGHTS = [0, 60] as const
const ranges: Partial<Record<keyof Settings, readonly [number, number]>> = {
  cardSize: [60, 180], textSize: [80, 140], subtitleSize: SUBTITLE_SIZES, subtitlePosition: SUBTITLE_HEIGHTS, subtitleOpacity: [30, 100], subtitleBackground: [0, 100],
}
/** Ignore anything this version can't use. Leave it on the server for the devices that can. */
function valid(key: string, value: unknown) {
  if (key.startsWith(library)) return key.length > library.length && !key.includes('/') && typeof value === 'boolean'
  if (key.startsWith(segment)) return Object.hasOwn(usual.segmentActions, key.slice(segment.length)) && SEGMENT_ACTIONS.some(([action]) => value === action)
  if (deviceKeys.includes(key) || !Object.hasOwn(usual, key)) return false
  if (key === 'homeSections') return Array.isArray(value) && new Set(value).size === value.length && value.every((section) => typeof section === 'string' && Object.hasOwn(HOME_SECTIONS, section))
  if (key === 'hdr') return value === 'automatic' || value === 'off'
  if (key === 'normalization') return value === 'off' || value === 'track' || value === 'album'
  if (key === 'subtitleFont') return typeof value === 'string' && Object.hasOwn(SUBTITLE_FONTS, value)
  if (key === 'subtitleColor') return typeof value === 'string' && /^#[0-9a-f]{6}$/i.test(value)
  const options = choices[key as keyof Settings]
  if (options) return typeof value === 'number' && options.includes(value)
  const range = ranges[key as keyof Settings]
  if (range) return typeof value === 'number' && value >= range[0] && value <= range[1]
  return typeof value === 'boolean' && typeof usual[key as keyof Settings] === 'boolean'
}
function decode(key: string, text: string) {
  try { const value = JSON.parse(text); if (valid(key, value)) return value } catch { /* Just this setting is unreadable. */ }
}

/** Local values cover the shared ones without changing them. */
function apply({ shared, local }: Saved) {
  const { volume, muted, speed, lastLibrary } = settings.peek()
  const next: Settings = { ...usual, volume, muted, speed, lastLibrary, segmentActions: { ...usual.segmentActions }, hiddenLibraries: [] }
  for (const key of new Set([...Object.keys(shared), ...Object.keys(local)])) {
    const value = decode(key, local[key] ?? shared[key]?.value)
    if (value === undefined) continue
    if (key.startsWith(segment)) next.segmentActions[key.slice(segment.length)] = value
    else if (key.startsWith(library)) { if (value) next.hiddenLibraries.push(owner() + '/' + key.slice(library.length)) }
    else Object.assign(next, { [key]: value })
  }
  next.hiddenLibraries.sort()
  if (JSON.stringify(next) !== JSON.stringify(settings.peek())) settings.value = next
  if (JSON.stringify(local) !== JSON.stringify(localSettings.peek())) localSettings.value = local
}

function keep(next: Saved) {
  write(storageKey(), next)
  apply(next)
}

function use(from: Client | null) {
  active = from && { client: from }
  if (!active) return apply({ shared: {}, local: {} })
  const cache = saved(), old = read<Settings>('settings')
  if (!old || Object.keys(old).every((key) => deviceKeys.includes(key))) return apply(cache)
  // Let the first account inherit the old choices. Keep other people's libraries for their own first visit.
  const legacy = merged(old)
  for (const [key, value] of Object.entries(valuesOf(legacy, usual))) {
    if (!cache.shared[key] && decode(key, value) !== undefined) cache.shared[key] = { value, updated: 0 }
  }
  keep(cache)
  const others = legacy.hiddenLibraries.filter((id) => !id.startsWith(owner() + '/'))
  write('settings', { ...deviceValues(legacy), hiddenLibraries: others.length ? others : undefined })
}

const stamp = (shared: Shared, key: string, value: string) => ({ value, updated: Math.max(Date.now(), (shared[key]?.updated ?? 0) + 1) })

export function change(edit: Partial<Settings>) {
  if (!active) { settings.value = { ...settings.value, ...edit }; write('settings', settings.value); return }
  const device = deviceValues(edit)
  if (Object.keys(device).length) {
    settings.value = { ...settings.value, ...device }
    write('settings', { ...read<Partial<Settings>>('settings'), ...device })
  }
  const values = valuesOf(edit, settings.peek())
  if (!Object.keys(values).length) return
  const cache = saved()
  for (const [key, value] of Object.entries(values)) {
    if (Object.hasOwn(cache.local, key)) cache.local[key] = value
    else { cache.shared[key] = stamp(cache.shared, key, value); active.edited = true }
  }
  keep(cache)
  if (active.edited) refreshSettings()
}

export function setScope(key: string, scope: 'local' | 'shared' | 'publish') {
  if (!active) return
  const cache = saved()
  if (scope === 'local') {
    if (Object.hasOwn(cache.local, key)) return
    // A library that's visible has no entry in hiddenLibraries.
    const value = valuesOf(settings.peek())[key] ?? 'false'
    if (decode(key, value) === undefined) return
    cache.local[key] = value
  } else {
    if (!Object.hasOwn(cache.local, key)) return
    if (scope === 'publish') { cache.shared[key] = stamp(cache.shared, key, cache.local[key]); active.edited = true }
    delete cache.local[key]
  }
  keep(cache)
  if (scope !== 'local') refreshSettings()
}

/** The copy on disk includes edits made offline. Only send a value if it's newer than the one there. */
export function refreshSettings(): Promise<void> {
  const from = client.peek()
  if (from !== (active?.client ?? null)) use(from)
  if (!active) return Promise.resolve()
  return active.sending ??= exchange(active)
}

async function exchange(connection: Connection) {
  try {
    do {
      const found = await connection.client.preferences('bloomsettings')
      if (active !== connection) return
      const remote: Shared = JSON.parse(found.CustomPrefs?.bloom ?? '{}')
      if (!remote || typeof remote !== 'object' || Array.isArray(remote)) return
      // Another tab may have changed some settings while the request was away.
      const cache = saved()
      let send = false, received = false
      for (const key of new Set([...Object.keys(remote), ...Object.keys(cache.shared)])) {
        const other = remote[key], mine = cache.shared[key]
        if (mine && other && mine.updated === other.updated && mine.value === other.value) continue
        if (mine && (!other || !Number.isSafeInteger(other.updated) || mine.updated > other.updated)) {
          if (decode(key, mine.value) !== undefined) { remote[key] = mine; send = true }
        } else if (typeof other?.value === 'string' && Number.isSafeInteger(other.updated) && other.updated >= 0 && decode(key, other.value) !== undefined) {
          cache.shared[key] = other
          received = true
        }
      }
      connection.edited = false
      if (received) keep(cache)
      if (send) await connection.client.savePreferences({ Client: 'Bloom', CustomPrefs: { bloom: JSON.stringify(remote) } }, 'bloomsettings')
    } while (active === connection && connection.edited)
  } catch { /* Retry on return, reconnect or the next edit. */ }
  finally { connection.sending = undefined }
}

/** Another tab of Bloom changed something. How loud it is stays each tab's own. */
export function followOtherTabs() {
  addEventListener('storage', (event) => {
    if (active && event.key === 'bloom.' + storageKey()) apply(saved())
    if (event.key === 'bloom.settings') {
      const { volume, muted } = settings.peek(), next = merged(read('settings'))
      settings.value = active ? { ...settings.peek(), speed: next.speed, lastLibrary: next.lastLibrary } : { ...next, volume, muted }
    }
  })
}

export const resizeSubtitles = (by: number) => change({ subtitleSize: Math.min(SUBTITLE_SIZES[1], Math.max(SUBTITLE_SIZES[0], settings.value.subtitleSize + by)) })
/** One setting as a signal of its own, for what should only follow that one. */
export const pick = <K extends keyof Settings>(name: K) => computed(() => settings.value[name])

// MARK: Sorting and filtering

export const SORTS = {
  name: ['SortName', 'Name', false],
  added: ['DateCreated,SortName', 'Date added', true],
  released: ['PremiereDate,ProductionYear,SortName', 'Release date', true],
  rating: ['CommunityRating,SortName', 'Rating', true],
  critics: ['CriticRating,SortName', 'Critics', true],
  runtime: ['Runtime,SortName', 'Length', false],
  played: ['DatePlayed,SortName', 'Last played', true],
  playCount: ['PlayCount,SortName', 'Times played', true],
  parental: ['OfficialRating,SortName', 'Age rating', false],
  random: ['Random', 'Random', false],
  artist: ['AlbumArtist,SortName', 'Artist', false],
} as const satisfies Record<string, readonly [string, string, boolean]>
export type SortKey = keyof typeof SORTS

export interface LibraryOptions {
  sort: SortKey
  descending: boolean
  unplayed?: boolean
  played?: boolean
  favorite?: boolean
  resumable?: boolean
  hasSubtitles?: boolean
  only4K?: boolean
  genres: string[]
  tags: string[]
  ratings: string[]
  years: number[]
}
export const plainOptions: LibraryOptions = { sort: 'name', descending: false, genres: [], tags: [], ratings: [], years: [] }

export const libraryOptions = (key: string): LibraryOptions | null => { const saved = read<LibraryOptions>(`library/${key}`); return saved && saved.sort in SORTS ? { ...plainOptions, ...saved } : null }
export const saveLibraryOptions = (key: string, options: LibraryOptions) => write(`library/${key}`, options)

export const filterCount = (options: LibraryOptions) =>
  [options.unplayed, options.played, options.favorite, options.resumable, options.hasSubtitles, options.only4K].filter(Boolean).length + options.genres.length + options.tags.length + options.ratings.length + options.years.length
export const withoutFilters = ({ sort, descending }: LibraryOptions): LibraryOptions => ({ ...plainOptions, sort, descending })

export function optionsQuery(options: LibraryOptions): Query {
  const filters = [options.unplayed && 'IsUnplayed', options.played && 'IsPlayed', options.favorite && 'IsFavorite', options.resumable && 'IsResumable'].filter(Boolean)
  const keys = SORTS[options.sort][0]
  const list = (values: (string | number)[], between = '|') => (values.length ? [...values].sort().join(between) : undefined)
  return {
    sortBy: keys,
    // Only what someone chose turns around. Titles that are equal in it still go by name.
    sortOrder: keys.split(',').map((_, i) => (i === 0 && options.descending ? 'Descending' : 'Ascending')).join(),
    filters: filters.length ? filters.join() : undefined,
    genres: list(options.genres), tags: list(options.tags), officialRatings: list(options.ratings), years: list(options.years, ','),
    hasSubtitles: options.hasSubtitles || undefined, is4K: options.only4K || undefined,
  }
}
