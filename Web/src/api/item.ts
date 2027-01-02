// What can be said about an item from what the server sent.
import { TICKS, type Item, type MediaSource, type MediaStream, type NamedId, type UserData } from './types'

const VIDEOS = new Set(['Movie', 'Episode', 'Video', 'MusicVideo', 'Trailer', 'Recording'])
const PLAYABLE_FOLDERS = new Set(['Series', 'Season', 'BoxSet', 'Playlist', 'MusicAlbum', 'MusicArtist', 'MusicGenre', 'Genre', 'PhotoAlbum'])

/** A playlist says what's in it, but isn't something to listen to itself. */
export const isAudio = (item: Item) => item.Type === 'Audio' || item.Type === 'AudioBook' || (item.MediaType === 'Audio' && item.IsFolder !== true && item.Type !== 'Playlist')
export const isBook = (item: Item) => item.Type === 'Book' || item.MediaType === 'Book'
export const isPhoto = (item: Item) => item.Type === 'Photo' || item.MediaType === 'Photo'
/** Pictures and books have viewers of their own, and can't wait in a queue. */
export const isLookedAt = (item: Item) => isPhoto(item) || (isBook(item) && item.Type !== 'AudioBook')
export const isChannel = (item: Item) => item.Type === 'TvChannel' || item.Type === 'LiveTvChannel'
export const isProgram = (item: Item) => item.Type === 'Program' || item.Type === 'LiveTvProgram'
export const isVideo = (item: Item) => VIDEOS.has(item.Type ?? '') || (item.MediaType === 'Video' && item.IsFolder !== true)
/** Something that plays what's in it. */
export const isPlayableFolder = (item: Item) => PLAYABLE_FOLDERS.has(item.Type ?? '')
export const isMissing = (item: Item) => item.LocationType === 'Virtual'
export const isPlayed = (item: Item) => item.UserData?.Played === true

export const title = (item: Item): string => {
  if (!item.Name) return 'Untitled'
  // Music files often have their genres in lower case.
  return item.Type === 'MusicGenre' ? item.Name[0].toUpperCase() + item.Name.slice(1) : item.Name
}
export const runtime = (item: Item) => (item.RunTimeTicks ?? 0) / TICKS
export const resumePosition = (item: Item, data: UserData | undefined = item.UserData) => (data?.PlaybackPositionTicks ?? 0) / TICKS

/** From 0 to 1, or null when there's nothing to resume. */
export function progress(item: Item, data: UserData | undefined = item.UserData): number | null {
  const place = resumePosition(item, data), whole = runtime(item)
  if (place > 0 && whole > 0) return Math.min(1, place / whole)
  const percent = data?.PlayedPercentage ?? 0
  return percent > 0 && percent < 100 && isVideo(item) ? percent / 100 : null
}

export function episodeCode(item: Item): string | null {
  if (item.Type !== 'Episode' || item.IndexNumber == null) return null
  const end = item.IndexNumberEnd != null && item.IndexNumberEnd > item.IndexNumber ? `–${item.IndexNumberEnd}` : ''
  if (item.ParentIndexNumber == null) return `E${item.IndexNumber}${end}`
  return item.ParentIndexNumber === 0 ? `Special ${item.IndexNumber}${end}` : `S${item.ParentIndexNumber} E${item.IndexNumber}${end}`
}

// A collaboration can have both track and album credits. Only split a line when its names match.
export function linkedArtists(item: Item): NamedId[] {
  const line = artistLine(item)
  if (!line) return []
  for (const credits of [item.ArtistItems, item.AlbumArtists]) {
    if (credits?.length && credits.map((one) => one.Name).join(', ') === line) return credits
  }
  const first = item.ArtistItems?.[0] ?? item.AlbumArtists?.[0]
  return first ? [{ ...first, Name: line }] : []
}
export const artistLine = (item: Item) => (item.Artists?.length ? item.Artists.join(', ') : item.AlbumArtist ?? '')

export function yearLine(item: Item): string | null {
  const start = item.ProductionYear
  if (!start) return null
  if (item.Type !== 'Series') return String(start)
  if (item.Status === 'Continuing') return `${start} – Present`
  const end = Number(item.EndDate?.slice(0, 4))
  return end && end !== start ? `${start} – ${end}` : String(start)
}

export const count = (n: number) => (n === 1 ? '1 item' : `${n} items`)

/** A short second line for posters and rows. */
export function subtitle(item: Item): string {
  switch (item.Type) {
    case 'Episode': return [item.SeriesName, episodeCode(item)].filter(Boolean).join(' · ')
    case 'Season': return item.SeriesName ?? ''
    case 'MusicAlbum': return item.AlbumArtist ?? yearLine(item) ?? ''
    case 'Audio': return artistLine(item)
    case 'MusicVideo': return artistLine(item) || yearLine(item) || ''
    case 'BoxSet': case 'Playlist': case 'PhotoAlbum': case 'Folder': case 'CollectionFolder': return item.ChildCount ? count(item.ChildCount) : ''
    case 'Program': case 'LiveTvProgram': return item.ChannelName ?? ''
    // Their "year" is when they were born.
    case 'MusicArtist': case 'Person': return ''
    default: return yearLine(item) ?? ''
  }
}

export const date = (text?: string): Date | null => {
  if (!text) return null
  // Jellyfin writes up to seven decimals, and leaves out the zone when it's UTC.
  const plain = text.replace(/(\.\d{3})\d+/, '$1')
  const made = new Date(/Z$|[+-]\d\d:\d\d$/.test(plain) ? plain : plain + (plain.includes('T') ? 'Z' : 'T00:00:00Z'))
  return isNaN(made.getTime()) ? null : made
}
export const programStart = (item: Item) => date(item.StartDate)
export const programEnd = (item: Item) => date(item.EndDate)
/** The server keeps programs for up to a day after they're over, and finds those too. */
export const stillOn = (programs: Item[]) => programs.filter((one) => (programEnd(one)?.getTime() ?? Infinity) > Date.now())

/** Two copies of a playlist entry are two things, though they're the same item. */
export const rowId = (item: Item) => item.PlaylistItemId ?? item.Id

// MARK: Files and tracks

const isPicture = (stream: MediaStream) => stream.Codec === 'mjpeg' || stream.Codec === 'png'
export const videoOf = (source?: MediaSource) => source?.MediaStreams?.find((stream) => stream.Type === 'Video' && !isPicture(stream))
export const audioOf = (source?: MediaSource) => (source?.MediaStreams ?? []).filter((stream) => stream.Type === 'Audio')
export const subtitlesOf = (source?: MediaSource) => (source?.MediaStreams ?? []).filter((stream) => stream.Type === 'Subtitle')

/** "4K", "1080p" and so on, from the width as well as the height so that wide films aren't mislabelled. */
export function resolution(stream?: MediaStream): string | null {
  const width = stream?.Width, height = stream?.Height
  if (!width || !height) return null
  if (width >= 7000 || height >= 4000) return '8K'
  if (width >= 3200 || height >= 2000) return '4K'
  if (width >= 2400 || height >= 1400) return '1440p'
  if (width >= 1800 || height >= 1000) return '1080p'
  if (width >= 1200 || height >= 700) return '720p'
  return `${height}p`
}

export function rangeLabel(stream?: MediaStream): string | null {
  // Some films were made ordinary again and still say that they have Dolby Vision, which is only meant for the picture they had before.
  if (!stream || (stream.DvProfile && stream.DvProfile !== 5 && stream.ColorTransfer === 'bt709' && stream.VideoRangeType !== 'DOVIWithSDR')) return null
  const kind = stream.VideoRangeType ?? ''
  if (kind.startsWith('DOVI') || stream.VideoDoViTitle) return 'Dolby Vision'
  if (kind === 'HDR10Plus') return 'HDR10+'
  if (kind === 'HLG' || stream.ColorTransfer === 'arib-std-b67') return 'HLG'
  if (kind === 'HDR10' || stream.ColorTransfer === 'smpte2084') return 'HDR10'
  return stream.VideoRange === 'HDR' ? 'HDR' : null
}

// The three-letter codes that browsers don't know under that name.
const OLD_CODES: Record<string, string> = { alb: 'sq', arm: 'hy', baq: 'eu', bur: 'my', chi: 'zh', cze: 'cs', dut: 'nl', fre: 'fr', geo: 'ka', ger: 'de', gre: 'el', ice: 'is', mac: 'mk', mao: 'mi', may: 'ms', per: 'fa', rum: 'ro', slo: 'sk', tib: 'bo', wel: 'cy' }
let names: Intl.DisplayNames | undefined
export function languageName(code?: string): string | null {
  const plain = code?.toLowerCase()
  if (!plain || ['und', 'unk', 'mis', 'zxx'].includes(plain)) return null
  try {
    names ??= new Intl.DisplayNames(['en'], { type: 'language', fallback: 'none' })
    const name = names.of(OLD_CODES[plain] ?? plain)
    if (name) return name[0].toUpperCase() + name.slice(1)
  } catch { /* It isn't a code. */ }
  return code!.toUpperCase()
}

export function channelLabel(channels?: number): string | null {
  if (!channels) return null
  return ({ 1: 'Mono', 2: 'Stereo', 6: '5.1', 7: '6.1', 8: '7.1' } as Record<number, string>)[channels] ?? `${channels} channels`
}

export function codecLabel(stream: MediaStream): string | null {
  const codec = stream.Codec?.toLowerCase()
  if (!codec) return null
  if (stream.AudioSpatialFormat && stream.AudioSpatialFormat !== 'None') return stream.AudioSpatialFormat === 'DolbyAtmos' ? 'Atmos' : 'DTS:X'
  if (/atmos/i.test(stream.Profile ?? '')) return 'Atmos'
  const known: Record<string, string> = {
    eac3: 'Dolby Digital+', ac3: 'Dolby Digital', truehd: 'TrueHD', opus: 'Opus', vorbis: 'Vorbis', subrip: 'SRT', webvtt: 'VTT', vtt: 'VTT',
    pgssub: 'PGS', hdmv_pgs_subtitle: 'PGS', dvdsub: 'VobSub', dvd_subtitle: 'VobSub', dvbsub: 'DVB', dvb_subtitle: 'DVB', mov_text: 'Text',
  }
  if (codec === 'dts' || codec === 'dca') return stream.Profile?.includes('HD') ? 'DTS-HD' : 'DTS'
  return known[codec] ?? (codec.startsWith('pcm') ? 'PCM' : codec.toUpperCase())
}

/** The name of a track in the player. */
export function trackTitle(stream: MediaStream): string {
  const parts: string[] = [], language = languageName(stream.Language)
  if (language) parts.push(language)
  if (stream.Title && stream.Title.toLowerCase() !== language?.toLowerCase()) parts.push(stream.Title)
  if (!parts.length) parts.push(stream.DisplayTitle ?? `Track ${stream.Index + 1}`)
  if (stream.IsForced && !/forced/i.test(parts.join())) parts.push('Forced')
  if (stream.IsHearingImpaired && !parts.join().includes('SDH')) parts.push('SDH')
  return parts.join(', ')
}

export const formatLabel = (source: MediaSource) => [resolution(videoOf(source)), rangeLabel(videoOf(source))].filter(Boolean).join(' ')

/** Names versions by what sets them apart. */
export function versionNames(sources: MediaSource[]): string[] {
  const labels = sources.map(formatLabel)
  if (new Set(labels).size === labels.length && !labels.includes('')) return labels
  const own = sources.map((source, i) => source.Name ?? `Version ${i + 1}`)
  return own.map((name, i) => (own.filter((other) => other === name).length > 1 ? `${name} (${i + 1})` : name))
}

/** One version only, with the audio track that starts with it. */
export function formatBadges(item: Item, local?: MediaSource): string[] {
  if (!isVideo(item) || isMissing(item) || item.Seerr) return []
  const first = item.MediaSources?.[0]
  const source = local ?? (first?.MediaStreams?.length ? first : { ...first, MediaStreams: item.MediaStreams })
  const video = videoOf(source), tracks = audioOf(source), audio = tracks.find((one) => one.Index === source.DefaultAudioStreamIndex) ?? tracks[0]
  const range = rangeLabel(video), codec = audio && codecLabel(audio)
  const sound = codec === 'Atmos' || codec === 'DTS:X' ? codec : channelLabel(audio?.Channels) ?? codec
  return [resolution(video), range === 'Dolby Vision' ? 'DV' : range, sound].filter((one): one is string => !!one)
}

/** Jellyfin can put every edition of the same title in Continue watching. */
export const resumeKey = (item: Item) => JSON.stringify(item.Type !== 'Episode' ? [item.Type, title(item), item.ProductionYear ?? 0] : item.IndexNumber == null ? [item.Id] : [item.SeriesId ?? item.SeriesName ?? item.Id, item.ParentIndexNumber ?? -1, item.IndexNumber])
