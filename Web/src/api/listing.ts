// A TMDB number is unique only within its kind. Keep the kind even in the history and in saved suggestions.
import { TICKS, type Item } from './types'

export interface SeerrUser {
  id: number
  jellyfinUserId?: string
  displayName?: string
  seesAll?: boolean
  permissions?: number
  applicationUrl?: string
  partialRequestsEnabled?: boolean
  enableSpecialEpisodes?: boolean
}
interface Season { seasonNumber: number; status?: number; status4k?: number; episodeCount?: number; name?: string; airDate?: string }
export interface Episode { seasonNumber: number; episodeNumber: number }
interface Download { downloadId?: string; episode?: Episode; size: number; sizeLeft: number; status?: string; estimatedCompletionTime?: string }
export interface SeerrMedia {
  id?: number
  tmdbId?: number
  mediaType?: string
  status?: number
  status4k?: number
  jellyfinMediaId?: string
  serviceId?: number
  downloadStatus?: Download[]
  downloadStatus4k?: Download[]
  seasons?: Season[]
  requests?: SeerrRequest[]
}
export interface SeerrRequest {
  id: number
  status: number
  type?: string
  is4k?: boolean
  media?: SeerrMedia
  requestedBy?: SeerrUser
  seasons?: Season[]
  createdAt?: string
  updatedAt?: string
}
interface Named { id: number; name?: string; profilePath?: string; profile_path?: string }
interface Countries { results?: { iso_3166_1: string; rating?: string; release_dates?: {certification?: string; type?: number; release_date?: string}[] }[] }
export interface SeerrTitle extends Named {
  title?: string
  mediaType?: string
  originalTitle?: string
  originalName?: string
  originalLanguage?: string
  genreIds?: number[]
  genres?: Named[]
  keywords?: Named[]
  createdBy?: Named[]
  productionCompanies?: Named[]
  networks?: Named[]
  releaseDate?: string
  firstAirDate?: string
  lastAirDate?: string
  birthday?: string
  deathday?: string
  overview?: string
  biography?: string
  tagline?: string
  status?: string
  runtime?: number
  episodeRunTime?: number[]
  voteCount?: number
  voteAverage?: number
  popularity?: number
  adult?: boolean
  backdropPath?: string
  posterPath?: string
  mediaInfo?: SeerrMedia
  externalIds?: { imdbId?: string; tvdbId?: number }
  seasons?: Season[]
  collection?: Named
  contentRatings?: Countries
  releases?: Countries
  character?: string
  job?: string
  credits?: { cast?: SeerrTitle[]; crew?: SeerrTitle[] }
  relatedVideos?: { name?: string; type?: string; key?: string; site?: string; url?: string }[]
}

export function pathFor(item: Item) {
  const kind = item.Type === 'Series' ? 'tv' : item.Type === 'Movie' ? 'movie' : item.Type === 'Person' ? 'person' : ''
  const id = Number(item.ProviderIds?.Tmdb ?? item.Seerr?.id)
  return kind && Number.isSafeInteger(id) && id > 0 ? `/${kind}/${id}` : ''
}
export const requestId = (item: Item) => pathFor(item).slice(1).replace('/', '-')
export function pathOf(id: string) {
  if (!/^(movie|tv|person)-[1-9]\d*$/.test(id)) throw Error('Invalid title.')
  return '/' + id.replace('-', '/')
}

export function creditsFor(info: SeerrTitle): Item[] {
  const crew = info.credits?.crew?.filter((one) => ['Director', 'Writer', 'Screenplay'].includes(one.job ?? '')) ?? []
  const creators = info.createdBy?.map((one) => ({ ...one, profilePath: one.profilePath ?? one.profile_path, job: 'Creator' })) ?? []
  const makers = info.mediaType === 'tv' ? creators : crew.map((one) => ({ ...one, job: one.job === 'Director' ? 'Director' : 'Writer' }))
  const people = [...makers, ...info.credits?.cast?.slice(0, 30) ?? []]
  return people.flatMap((one) => listed({ ...one, mediaType: 'person' }) ?? [])
}

function rating(info: SeerrTitle) {
  const region = typeof Intl.Locale === 'function' ? new Intl.Locale(Intl.DateTimeFormat().resolvedOptions().locale).region : undefined
  for (const country of [region, 'US']) {
    const name = info.contentRatings?.results?.find((one) => one.iso_3166_1 === country)?.rating
      || info.releases?.results?.find((one) => one.iso_3166_1 === country)?.release_dates?.find((one) => one.certification)?.certification
    if (name) return name
  }
}
export function listed(info: SeerrTitle, fallbackKind = 'movie'): Item | null {
  const kind = info.mediaType || fallbackKind, type = kind === 'tv' ? 'Series' : kind === 'movie' ? 'Movie' : kind === 'person' ? 'Person' : ''
  const name = info.title || info.name || info.originalTitle || info.originalName
  if (!type || !name || info.adult || !Number.isSafeInteger(info.id) || info.id <= 0) return null
  const date = info.releaseDate || info.firstAirDate || info.birthday
  const item: Item = {
    Id: `tmdb/${kind}/${info.id}`, Type: type, Name: name, OriginalTitle: info.originalTitle || info.originalName,
    Overview: info.overview || info.biography, PremiereDate: date || undefined,
    ProviderIds: { Tmdb: String(info.id) }, Seerr: { ...info, mediaType: kind, genreIds: info.genreIds ?? info.genres?.map((one) => one.id) },
    ExternalUrls: [{ Name: 'TMDB', Url: `https://www.themoviedb.org/${kind}/${info.id}` }],
  }
  if (type === 'Person') { item.EndDate = info.deathday; return item }
  item.ProductionYear = Number(date?.slice(0, 4)) || undefined
  if (info.tagline) item.Taglines = [info.tagline]
  if (info.voteCount && Number.isFinite(info.voteAverage)) item.CommunityRating = info.voteAverage
  if (info.releases || info.contentRatings) item.OfficialRating = rating(info)
  if (kind === 'tv') {
    item.ChildCount = info.seasons?.filter((one) => one.seasonNumber > 0).length
    item.Status = ['Returning Series', 'In Production'].includes(info.status ?? '') ? 'Continuing' : info.status
    if (item.Status !== 'Continuing') item.EndDate = info.lastAirDate
  }
  const imdb = info.externalIds?.imdbId
  if (imdb && /^tt\d+$/.test(imdb)) {
    item.ProviderIds!.Imdb = imdb
    item.ExternalUrls!.push({ Name: 'IMDb', Url: `https://www.imdb.com/title/${imdb}/` })
  }
  const minutes = info.runtime || info.episodeRunTime?.[0]
  if (minutes) item.RunTimeTicks = minutes * 60 * TICKS
  item.Genres = info.genres?.flatMap((one) => one.name ? [one.name] : [])
  item.Studios = (kind === 'tv' ? info.networks : info.productionCompanies)?.map((one) => ({ Name: one.name }))
  if (info.credits || info.createdBy) item.People = creditsFor(item.Seerr!).map(({ Id, Name, Seerr }) => ({ Id, Name, Type: Seerr?.job ?? 'Actor', Role: Seerr?.character, PrimaryImageTag: Seerr?.profilePath }))
  const videos = info.relatedVideos?.filter((one) => one.site === 'YouTube' && /^[\w-]{11}$/.test(one.key ?? '')).reverse() ?? []
  const trailer = videos.find((one) => one.type === 'Trailer' && /official/i.test(one.name ?? '')) ?? videos.find((one) => one.type === 'Trailer') ?? videos.find((one) => one.type === 'Teaser')
  if (trailer) item.RemoteTrailers = [{ Name: trailer.name, Url: 'https://www.youtube.com/watch?v=' + trailer.key }]
  return item
}

export function distinct(items: (Item | null)[]) {
  const seen = new Set<string>()
  return items.filter((item): item is Item => !!item && !seen.has(item.Id) && !!seen.add(item.Id))
}
