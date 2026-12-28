// Works out how a title is played: which file, which tracks, and what the server has to change first.
import { app } from './app.js'
import { TICKS } from './api.js'
import { prefs } from './preferences.js'
import * as text from './text.js'
import { abilities } from './engines.js'
import * as volume from './volume.js'

const TEXT_SUBTITLES = ['srt', 'subrip', 'ass', 'ssa', 'vtt', 'webvtt', 'mov_text', 'text', 'ttml', 'smi', 'sub']
export const isText = (stream) => stream.IsTextSubtitleStream || TEXT_SUBTITLES.includes(String(stream.Codec).toLowerCase())
export const isPGS = (stream) => /pgs/i.test(stream.Codec || '')

export function deviceProfile(can, limit) {
  const about = (Property, Condition, Value) => ({ Condition, Property, Value, IsRequired: false })
  return {
    Name: 'Bloom', MaxStreamingBitrate: limit, MaxStaticBitrate: limit, MusicStreamingTranscodingBitrate: 320000,
    DirectPlayProfiles: [{ Type: 'Video', Container: can.containers, VideoCodec: can.video, AudioCodec: can.audio }],
    TranscodingProfiles: [{ Type: 'Video', Container: 'ts', VideoCodec: 'hevc,h264', AudioCodec: can.streamAudio, Protocol: 'hls', Context: 'Streaming', MaxAudioChannels: '6', MinSegments: 1, BreakOnNonKeyFrames: false }],
    ContainerProfiles: [],
    CodecProfiles: [
      { Type: 'Video', Codec: 'h264', Conditions: [about('VideoBitDepth', 'LessThanEqual', '8'), about('VideoLevel', 'LessThanEqual', '52')] },
      { Type: 'Video', Conditions: [about('Width', 'LessThanEqual', String(can.width))] },
    ],
    // Bloom draws text by itself. Pictures it can't read from the file are drawn into the video by the server.
    SubtitleProfiles: TEXT_SUBTITLES.map((Format) => ({ Format, Method: 'External' })),
  }
}

/** The track to listen to: what was chosen last, then the settings, then what the server says. One the TV can't play gives way to its like. */
export function chooseAudio(streams, usual, { wanted, language, codecs }) {
  if (!streams.length) return null
  const canPlay = (x) => codecs.split(',').includes(String(x.Codec).toLowerCase())
  const like = (one) => streams.filter((x) => x.Language === one.Language)
  let pick = wanted && (like(wanted).find((x) => x.Title === wanted.Title) || like(wanted)[0])
  if (!pick && language) pick = streams.find((x) => text.speaks(x, language))
  if (!pick) pick = streams.find((x) => x.Index === usual) || streams.find((x) => x.IsDefault) || streams[0]
  // Films often have the same sound twice, once in a format that's only for receivers.
  if (!canPlay(pick)) pick = like(pick).find((x) => canPlay(x) && !/comment/i.test(x.Title || '')) || pick
  return pick
}

export function chooseSubtitle(streams, usual, { wanted, isOff, mode, language }) {
  if (isOff || !streams.length) return null
  if (wanted) {
    const same = streams.filter((x) => x.Language === wanted.Language), kind = same.filter((x) => !!x.IsForced === !!wanted.IsForced)
    const found = kind.find((x) => x.Title === wanted.Title) || kind[0] || same[0]
    if (found) return found
  }
  if (mode === 'off') return null
  const standard = streams.find((x) => x.Index === usual) || null
  if (mode !== 'always' && !(language && standard)) return standard
  const inLanguage = language ? streams.filter((x) => text.speaks(x, language)) : streams
  // Text is quicker to show than pictures, and forced tracks only have the odd line.
  const full = inLanguage.filter((x) => !x.IsForced)
  return full.find(isText) || full[0] || standard || (mode === 'always' ? inLanguage[0] || null : null)
}

/** What was picked by hand, so that the next episode has the same. */
export const picked = { audio: null, subtitle: null, isOff: false }

/** `options` has `from`, `audio` and `subtitle` as numbers of streams (-1 for no subtitles), `source`, `tries`, how often it has failed, and `isDrawn` when the subtitle can't be read here and the server has to draw it. */
export async function makeSession(item, options = {}) {
  const { client } = app, can = abilities(), limit = (options.bitrate == null ? prefs.bitrate : options.bitrate) * 1000000 || 1000000000, tries = options.tries || 0
  const isLive = item.Type === 'TvChannel'
  const start = isLive ? 0 : options.from != null ? options.from : startOf(item)
  const ask = async (extra) => {
    const answer = await client.playbackInfo(item.Id, Object.assign({
      UserId: client.user, MaxStreamingBitrate: limit, StartTimeTicks: Math.round(start * TICKS), MediaSourceId: options.source || null, SubtitleStreamIndex: -1,
      DeviceProfile: deviceProfile(can, limit), EnableDirectPlay: tries < 1, EnableDirectStream: tries < 2, EnableTranscoding: true, AllowVideoStreamCopy: tries < 2, AllowAudioStreamCopy: true, AutoOpenLiveStream: true,
    }, extra))
    if (answer.ErrorCode) throw new Error({ NotAllowed: 'You don’t have permission to play this.', RateLimitExceeded: 'The server is streaming to as many devices as it allows.' }[answer.ErrorCode] || 'The server can’t play this.')
    if (!answer.MediaSources || !answer.MediaSources.length) throw new Error('The server can’t play this.')
    return answer
  }
  const [first, full] = await Promise.all([ask({ AudioStreamIndex: options.audio }), client.item(item.Id).catch(() => item)])
  let answer = first, source = answer.MediaSources[0]
  // Asked how to play a file, some servers name the first track the TV can read, whatever its language. The title itself has the right one.
  const itself = (full.MediaSources || []).find((x) => x.Id === source.Id) || source
  const streams = (type) => (source.MediaStreams || []).filter((x) => x.Type === type)
  const video = streams('Video')[0]
  const audio = options.audio != null ? streams('Audio').find((x) => x.Index === options.audio) : chooseAudio(streams('Audio'), itself.DefaultAudioStreamIndex, { wanted: picked.audio, language: prefs.audioLanguage, codecs: can.audio })
  let subtitle = options.subtitle != null ? streams('Subtitle').find((x) => x.Index === options.subtitle) || null : chooseSubtitle(streams('Subtitle'), itself.DefaultSubtitleStreamIndex, { wanted: picked.subtitle, isOff: picked.isOff, mode: prefs.subtitles, language: prefs.subtitleLanguage })
  // Dolby Vision without an HDR10 picture under it comes out green and purple.
  const isOnlyDolbyVision = video && video.DvProfile === 5
  const needs = { MediaSourceId: source.Id }
  if (audio && audio.Index !== source.DefaultAudioStreamIndex) needs.AudioStreamIndex = audio.Index
  const isDrawn = !!subtitle && !!options.isDrawn, canRead = subtitle && !isDrawn && (isText(subtitle) || (isPGS(subtitle) && canReadFile(source) && !subtitle.IsExternal))
  // A subtitle nobody chose isn't worth making the server draw it into every frame.
  if (subtitle && !canRead) { if (options.subtitle != null) needs.SubtitleStreamIndex = subtitle.Index; else subtitle = null }
  // The server would only offer text as a file. It draws what the profile says this TV has no use for.
  if (isDrawn) Object.assign(needs, { SubtitleStreamIndex: subtitle.Index, EnableDirectPlay: false, DeviceProfile: Object.assign(deviceProfile(can, limit), { SubtitleProfiles: [] }) })
  if (isOnlyDolbyVision) Object.assign(needs, { EnableDirectPlay: false, EnableDirectStream: false, AllowVideoStreamCopy: false })
  if (Object.keys(needs).length > 1) { answer = await ask(needs); source = answer.MediaSources[0] }
  const isDirect = !!source.SupportsDirectPlay && tries < 1 && !isDrawn && !isOnlyDolbyVision
  if (!isDirect && !source.TranscodingUrl) throw new Error('The server can’t stream this.')
  let url = isDirect ? fileURL(client, item, source, answer.PlaySessionId) : client.base + source.TranscodingUrl
  // For live channels the server forgets that a copy of the video was no use.
  if (!isDirect && tries > 1 && !/AllowVideoStreamCopy/i.test(url)) url += '&AllowVideoStreamCopy=false'
  return {
    item, full, source, url, start, isLive, tries, audio, subtitle, video, isDirect, bitrate: options.bitrate,
    id: answer.PlaySessionId, audios: streams('Audio'), subtitles: streams('Subtitle'),
    isBurnedIn: needs.SubtitleStreamIndex != null, isDrawn, method: isDirect ? 'DirectPlay' : source.SupportsDirectStream ? 'DirectStream' : 'Transcode',
    length: (source.RunTimeTicks || item.RunTimeTicks || 0) / TICKS, is4K: !!video && video.Width > 1920, madeAt: Date.now(),
  }
}

export const canReadFile = (source) => /mkv|matroska/i.test(source.Container || '') && source.Protocol !== 'Http' && !source.IsInfiniteStream
export const fileURL = (client, item, source, session) => client.url(`/Videos/${item.Id}/stream${source.Container ? `.${source.Container.split(',')[0]}` : ''}`, { static: true, mediaSourceId: source.Id, tag: source.ETag, playSessionId: session, liveStreamId: source.LiveStreamId, deviceId: client.deviceId, ApiKey: client.token })

/** Where to start. Something that's nearly over starts again. */
export function startOf(item) {
  const at = text.place(item), all = text.seconds(item)
  return all && at > all - 15 ? 0 : at
}

// Telling the server

export function report(session, kind, { time, isPaused }) {
  const { client } = app
  if (!client) return Promise.resolve()
  const body = {
    ItemId: session.item.Id, MediaSourceId: session.source.Id, PlaySessionId: session.id, LiveStreamId: session.source.LiveStreamId, PositionTicks: Math.round(time * TICKS),
    IsPaused: isPaused, IsMuted: volume.isMuted(), CanSeek: !session.isLive, VolumeLevel: volume.level(), AudioStreamIndex: session.audio ? session.audio.Index : null, SubtitleStreamIndex: session.subtitle ? session.subtitle.Index : -1,
    PlayMethod: session.method, RepeatMode: 'RepeatNone', EventName: kind === 'progress' ? (isPaused ? 'pause' : 'timeupdate') : undefined,
  }
  const sent = client.post({ start: '/Sessions/Playing', progress: '/Sessions/Playing/Progress', stop: '/Sessions/Playing/Stopped' }[kind], body).catch(() => {})
  if (kind !== 'stop') return sent
  client.forget()
  return sent.then(() => {
    if (!session.isDirect) client.send('DELETE', '/Videos/ActiveEncodings', { deviceId: client.deviceId, playSessionId: session.id }).catch(() => {})
    if (session.source.RequiresClosing && session.source.LiveStreamId) client.send('POST', '/LiveStreams/Close', { liveStreamId: session.source.LiveStreamId }).catch(() => {})
  })
}

/** What's played after an episode. Specials don't follow the last regular one. */
export async function neighbours(item) {
  if (item.Type === 'TvChannel') { const list = await app.client.channels(), at = list.findIndex((x) => x.Id === item.Id); return { before: list[at - 1] || null, after: list[at + 1] || null } }
  if (item.Type !== 'Episode' || !item.SeriesId) return { before: null, after: null }
  const all = (await app.client.episodes(item.SeriesId)).filter((x) => x.LocationType !== 'Virtual')
  return around(all, item)
}
export function around(all, item) {
  const isSpecial = all.some((x) => x.Id === item.Id && x.ParentIndexNumber === 0), list = isSpecial ? all : all.filter((x) => x.ParentIndexNumber !== 0)
  const same = (a, b) => a.IndexNumber != null && a.IndexNumber === b.IndexNumber && a.ParentIndexNumber === b.ParentIndexNumber
  const at = list.findIndex((x) => x.Id === item.Id)
  if (at < 0) return { before: null, after: null }
  // A library can hold an episode twice.
  let after = at + 1, before = at - 1
  while (list[after] && same(list[after], list[at])) after++
  while (list[before] && same(list[before], list[at])) before--
  return { before: list[before] || null, after: list[after] || null }
}
