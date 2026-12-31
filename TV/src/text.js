// Words made from what the server knows about a title.
import { TICKS } from './api.js'

export const runtime = (seconds) => {
  const minutes = Math.max(1, Math.round(seconds / 60))
  if (minutes < 60) return `${minutes}m`
  return minutes % 60 ? `${Math.floor(minutes / 60)}h ${minutes % 60}m` : `${minutes / 60}h`
}
export const left = (seconds) => {
  const minutes = Math.max(1, Math.ceil(seconds / 60))
  if (minutes < 60) return `${minutes} min left`
  return minutes % 60 ? `${Math.floor(minutes / 60)} hr ${minutes % 60} min left` : `${minutes / 60} hr left`
}
export const clock = (seconds) => {
  const total = Math.floor(Math.max(0, seconds || 0)), h = Math.floor(total / 3600), m = Math.floor(total / 60) % 60, s = total % 60
  return h ? `${h}:${pad(m)}:${pad(s)}` : `${m}:${pad(s)}`
}
const pad = (n) => (n < 10 ? `0${n}` : `${n}`)

export const seconds = (item) => (item.RunTimeTicks || 0) / TICKS
export const place = (item) => ((item.UserData && item.UserData.PlaybackPositionTicks) || 0) / TICKS
export const isPlayed = (item) => !!(item.UserData && item.UserData.Played)
/** How much has been watched, from 0 to 1. */
export const progress = (item) => (seconds(item) ? Math.min(1, place(item) / seconds(item)) : 0)
export const code = (item) => (item.IndexNumber == null ? '' : item.ParentIndexNumber === 0 ? `Special ${item.IndexNumber}` : item.ParentIndexNumber == null ? `E${item.IndexNumber}` : `S${item.ParentIndexNumber} E${item.IndexNumber}`)

export function year(item) {
  const from = item.ProductionYear
  if (!from) return ''
  if (item.Type !== 'Series') return `${from}`
  const to = item.EndDate ? new Date(item.EndDate).getFullYear() : 0
  return item.Status === 'Continuing' ? `${from} to now` : to && to !== from ? `${from} to ${to}` : `${from}`
}

/** What a card is called. "Season 1" says little by itself, so a season goes by the name of its show, as an episode does. */
export const name = (item) => ((item.Type === 'Episode' || item.Type === 'Season') && item.SeriesName) || item.Name

/** The line under a title in a row or a grid. */
export function line(item, isNew) {
  if (item.Type === 'Episode') return [code(item), item.Name].filter(Boolean).join(' · ')
  const count = item.UserData && item.UserData.UnplayedItemCount
  const unwatched = isNew && count ? `${count} unwatched` : ''
  if (item.Type === 'Season' && item.SeriesName) return [item.Name, unwatched].filter(Boolean).join(' · ')
  if (unwatched && item.Type === 'Series') return unwatched
  if (item.Type === 'TvChannel') return item.CurrentProgram ? item.CurrentProgram.Name : ''
  return year(item)
}

/** The line under something to carry on with. */
export function watchLine(item) {
  const parts = item.Type === 'Episode' ? [code(item)] : []
  if (place(item) && seconds(item)) parts.push(left(seconds(item) - place(item)))
  else if (item.Type === 'Episode') parts.push(item.Name)
  else parts.push(year(item))
  return parts.filter(Boolean).join(' · ')
}

const names = { eng: 'English', fre: 'French', fra: 'French', ger: 'German', deu: 'German', spa: 'Spanish', ita: 'Italian', jpn: 'Japanese', kor: 'Korean', chi: 'Chinese', zho: 'Chinese', hin: 'Hindi', por: 'Portuguese', rus: 'Russian', ara: 'Arabic', dut: 'Dutch', nld: 'Dutch', swe: 'Swedish', nor: 'Norwegian', nob: 'Norwegian', dan: 'Danish', fin: 'Finnish', pol: 'Polish', tur: 'Turkish', cze: 'Czech', ces: 'Czech', hun: 'Hungarian', gre: 'Greek', ell: 'Greek', heb: 'Hebrew', tha: 'Thai', vie: 'Vietnamese', ind: 'Indonesian', ukr: 'Ukrainian', rum: 'Romanian', ron: 'Romanian', bul: 'Bulgarian', hrv: 'Croatian', slo: 'Slovak', slk: 'Slovak', slv: 'Slovenian', srp: 'Serbian', may: 'Malay', msa: 'Malay', cat: 'Catalan', est: 'Estonian', lav: 'Latvian', lit: 'Lithuanian', ice: 'Icelandic', isl: 'Icelandic', tam: 'Tamil', tel: 'Telugu', pan: 'Punjabi', urd: 'Urdu', ben: 'Bengali', fil: 'Filipino', per: 'Persian', fas: 'Persian' }
export const languageName = (code) => names[code.toLowerCase()] || code.toUpperCase()
export const LANGUAGES = [['', 'Any']].concat(['eng', 'spa', 'fre', 'ger', 'ita', 'por', 'dut', 'pol', 'swe', 'dan', 'nor', 'fin', 'tur', 'ara', 'hin', 'jpn', 'kor', 'chi', 'rus', 'ukr'].map((code) => [code, languageName(code)]))
export const language = (stream) => (stream.Language && stream.Language !== 'und' ? languageName(stream.Language) : '')
export const speaks = (stream, wanted) => !!wanted && !!stream.Language && language(stream) === (names[wanted] || wanted)

/** The name of an audio or subtitle track. */
export function track(stream, isAudio) {
  const parts = [], spoken = language(stream), title = (stream.Title || '').trim()
  if (spoken) parts.push(spoken)
  // A title such as "AC3 5.1 @ 640 kbps" says less than the language does.
  if (title && title.toLowerCase() !== spoken.toLowerCase() && !(spoken && isAudio && /\d(\.\d| ?kbps)|dolby|dts|aac|surround|stereo/i.test(title))) parts.push(title)
  if (!parts.length) parts.push(stream.DisplayTitle || `Track ${stream.Index + 1}`)
  if (stream.IsForced && !/forced/i.test(parts.join())) parts.push('forced')
  if (stream.IsHearingImpaired && !/sdh/i.test(parts.join())) parts.push('SDH')
  const name = parts.join(', '), channels = { 1: 'mono', 2: 'stereo', 6: '5.1', 7: '6.1', 8: '7.1' }[stream.Channels]
  return isAudio && channels ? `${name} ${channels}` : name
}

export function versionName(source, index = 0) {
  const video = (source.MediaStreams || []).find((x) => x.Type === 'Video') || {}
  const size = video.Width >= 3800 ? '4K' : video.Height ? video.Height + 'p' : ''
  const label = [size, (video.Codec || '').toUpperCase(), video.VideoRangeType || video.VideoRange].filter(Boolean).join(' · ')
  return [source.Name || 'Version ' + (index + 1), label].filter(Boolean).join(' · ')
}

export function date(value) {
  if (!value) return ''
  const day = new Date(value)
  return isNaN(day.getTime()) ? '' : day.toLocaleDateString(undefined, { day: 'numeric', month: 'long', year: 'numeric', timeZone: 'UTC' })
}
