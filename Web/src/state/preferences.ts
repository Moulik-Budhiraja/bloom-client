import { computed, signal } from '@preact/signals'
import type { Query } from '../api/client'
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
  for (const [name, value] of Object.entries(saved ?? {})) if (name in usual && typeof value === typeof (usual as any)[name]) all[name] = value
  all.segmentActions = { ...usual.segmentActions, ...saved?.segmentActions }
  return all
}

export const settings = signal<Settings>(merged(read('settings')))

export function change(edit: Partial<Settings>) {
  settings.value = { ...settings.value, ...edit }
  write('settings', settings.value)
}
/** Another tab of Bloom changed something. How loud it is stays each tab's own, or the music in this one would go quiet because a video was muted there. */
export function followOtherTabs() {
  addEventListener('storage', (event) => { if (event.key === 'bloom.settings') { const { volume, muted } = settings.value; settings.value = { ...merged(read('settings')), volume, muted } } })
}

export const SUBTITLE_SIZES = [30, 300] as const, SUBTITLE_HEIGHTS = [0, 60] as const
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
