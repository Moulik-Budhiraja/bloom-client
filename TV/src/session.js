// Works out how a title is played: which file, which tracks, and what the server has to change first.
import { app } from './app.js'
import { TICKS } from './api.js'
import { isLocal, prefs, usualRate } from './preferences.js'
import { accountKey, read, write } from './store.js'
import * as text from './text.js'
import { abilities } from './engines.js'
import * as volume from './volume.js'

const TEXT_SUBTITLES = ['srt', 'subrip', 'ass', 'ssa', 'vtt', 'webvtt', 'mov_text', 'text', 'ttml', 'smi', 'sub']
export const isText = (stream) => stream.IsTextSubtitleStream || TEXT_SUBTITLES.includes(String(stream.Codec).toLowerCase())
export const isPGS = (stream) => /pgs/i.test(stream.Codec || '')

/** `limit` is in bits per second. With `isDrawing` the server puts the subtitles into the picture, so none are asked for apart from it. */
export function deviceProfile(can, limit, { hdr, maxHeight, audioChannels } = prefs, isDrawing) {
  const about = (Property, Condition, Value) => ({ Condition, Property, Value: String(Value), IsRequired: false })
  const width = maxHeight ? Math.min(can.width, Math.round(maxHeight * 16 / 9)) : can.width
  // Dolby Vision over an ordinary picture is that picture to whoever doesn't know it.
  const dim = hdr === 'off' ? ['hevc', 'vp9', 'av1'].map((Codec) => ({ Type: 'Video', Codec, Conditions: [about('VideoRangeType', 'EqualsAny', 'SDR|DOVIWithSDR')] })) : []
  return {
    Name: 'Bloom', MaxStreamingBitrate: limit, MaxStaticBitrate: limit, MusicStreamingTranscodingBitrate: 320000,
    DirectPlayProfiles: [{ Type: 'Video', Container: can.containers, VideoCodec: can.video, AudioCodec: can.audio }],
    TranscodingProfiles: [{ Type: 'Video', Container: 'ts', VideoCodec: 'hevc,h264', AudioCodec: can.streamAudio, Protocol: 'hls', Context: 'Streaming', MaxAudioChannels: String(audioChannels || 6), MinSegments: 1, BreakOnNonKeyFrames: false }],
    ContainerProfiles: [],
    CodecProfiles: [
      { Type: 'Video', Codec: 'h264', Conditions: [about('VideoBitDepth', 'LessThanEqual', 8), about('VideoLevel', 'LessThanEqual', 52)] },
      { Type: 'Video', Conditions: [about('Width', 'LessThanEqual', width)] },
    ].concat(dim, audioChannels ? { Type: 'VideoAudio', Conditions: [about('AudioChannels', 'LessThanEqual', audioChannels)] } : []),
    // Bloom draws text by itself. Pictures it can't read from the file are drawn into the video by the server.
    SubtitleProfiles: isDrawing ? [] : TEXT_SUBTITLES.map((Format) => ({ Format, Method: 'External' })),
  }
}

/** The track to listen to: what was chosen last, then what this TV has a setting for, then what the server says. One the TV can't play gives way to its like. */
export function chooseAudio(streams, usual, { wanted, remembered, language, codecs }) {
  if (!streams.length) return null
  const canPlay = (x) => codecs.split(',').includes(String(x.Codec).toLowerCase())
  const like = (one) => streams.filter((x) => x.Language === one.Language)
  let pick = wanted && (like(wanted).find((x) => x.Title === wanted.Title) || like(wanted)[0])
  if (!pick && remembered != null) pick = streams.find((x) => x.Index === remembered)
  if (!pick && language) pick = streams.find((x) => text.speaks(x, language))
  if (!pick) pick = streams.find((x) => x.Index === usual) || streams.find((x) => x.IsDefault) || streams[0]
  // Films often have the same sound twice, once in a format that's only for receivers.
  if (!canPlay(pick)) pick = like(pick).find((x) => canPlay(x) && !/comment/i.test(x.Title || '')) || pick
  return pick
}

/** `mode` is null when the server has made the choice already, and then `usual` is the number of its track. `spoken` is the sound that goes with it. */
export function chooseSubtitle(streams, usual, { wanted, isOff, remembered, mode, language, spoken }) {
  if (isOff || !streams.length) return null
  if (wanted) {
    const same = streams.filter((x) => x.Language === wanted.Language), kind = same.filter((x) => !!x.IsForced === !!wanted.IsForced)
    const found = kind.find((x) => x.Title === wanted.Title) || kind[0] || same[0]
    if (found) return found
  }
  const standard = streams.find((x) => x.Index === usual) || null
  if (mode == null) return standard
  if (mode === 'None') return null
  if (remembered === -1) return null
  const known = remembered != null && streams.find((x) => x.Index === remembered)
  if (known) return known
  const isWanted = (x) => !language || text.speaks(x, language)
  const forced = streams.filter((x) => x.IsForced), foreign = forced.find(isWanted) || forced.find((x) => !text.language(x)) || null
  // Text is quicker to show than pictures, and forced tracks only have the odd line.
  const all = streams.filter((x) => !x.IsForced && isWanted(x)), full = all.find(isText) || all[0] || null
  if (mode === 'OnlyForced') return foreign
  if (mode === 'Smart') return spoken && language && text.speaks(spoken, language) ? foreign : full || foreign
  if (mode === 'Always') return full || standard || foreign
  return language && standard ? full || standard : standard
}
/** What the file itself has on. */
export const flagged = (streams) => streams.find((x) => x.IsExternal) || streams.find((x) => x.IsDefault) || streams.find((x) => x.IsForced) || null

/** What was picked by hand, so that the next episode has the same. It's for one show or film, and the next one starts from the settings again. */
export const picked = { audio: null, subtitle: null, isOff: false, of: null }
const familyOf = (item) => `${accountKey(app.account)} ${item.SeriesId || item.Id}`
export const pickedFor = (item) => (picked.of === familyOf(item) ? picked : {})
export function pick(item, change) {
  if (picked.of !== familyOf(item)) Object.assign(picked, { audio: null, subtitle: null, isOff: false, of: familyOf(item) })
  Object.assign(picked, change)
  // The server remembers what each title was played with, but goes by the account's settings. This is for a TV that has its own.
  const name = `picks ${accountKey(app.account)}`, all = read(name) || [], mine = Object.assign({}, all.find((x) => x.item === item.Id), { item: item.Id })
  if (change.audio) mine.audio = change.audio.Index
  if (change.isOff != null) mine.subtitle = change.subtitle ? change.subtitle.Index : -1
  write(name, [mine].concat(all.filter((x) => x.item !== item.Id)).slice(0, 300))
}
/** Another part of the same film goes on with what was picked. */
export function carryOn(from, to) { if (picked.of === familyOf(from)) picked.of = familyOf(to) }

/** Which sound and subtitle to begin with. The server has chosen by the account's settings, and where this TV has its own the choice is made here. */
export function chooseTracks(item, itself, sounds, words, codecs, options = {}) {
  const mine = pickedFor(item), kept = (read(`picks ${accountKey(app.account)}`) || []).find((x) => x.item === item.Id) || {}
  const hasOwnSound = ['AudioLanguagePreference', 'PlayDefaultAudioTrack', 'RememberAudioSelections'].some(isLocal)
  let audio
  if (options.audio != null && sounds.some((x) => x.Index === options.audio)) audio = sounds.find((x) => x.Index === options.audio)
  else if (!hasOwnSound) audio = chooseAudio(sounds, itself.DefaultAudioStreamIndex, { wanted: mine.audio, codecs })
  else {
    const byDefault = prefs.PlayDefaultAudioTrack ? sounds.find((x) => x.IsDefault) : null
    audio = chooseAudio(sounds, byDefault ? byDefault.Index : null, { wanted: mine.audio, remembered: prefs.RememberAudioSelections ? kept.audio : null, language: byDefault ? '' : prefs.AudioLanguagePreference, codecs })
  }
  if (options.subtitle != null) return { audio, subtitle: words.find((x) => x.Index === options.subtitle) || null }
  const usualSound = sounds.find((x) => x.Index === itself.DefaultAudioStreamIndex), isOther = prefs.SubtitleMode === 'Smart' && audio && usualSound && text.language(audio) !== text.language(usualSound)
  const isOwn = ['SubtitleMode', 'SubtitleLanguagePreference', 'RememberSubtitleSelections'].some(isLocal) || isOther
  const standard = isOwn && (isLocal('SubtitleMode') || isLocal('RememberSubtitleSelections')) ? (flagged(words) || {}).Index : itself.DefaultSubtitleStreamIndex
  const subtitle = chooseSubtitle(words, standard, { wanted: mine.subtitle, isOff: mine.isOff, remembered: isOwn && prefs.RememberSubtitleSelections ? kept.subtitle : null, mode: isOwn ? prefs.SubtitleMode : null, language: prefs.SubtitleLanguagePreference, spoken: audio })
  return { audio, subtitle }
}

/** `options` has `from`, `audio` and `subtitle` as numbers of streams (-1 for no subtitles), `source`, `tries`, how often it has failed, and `isDrawn` when the subtitle can't be read here and the server has to draw it. */
export async function makeSession(item, options = {}) {
  const { client } = app, can = abilities(), limit = (options.bitrate == null ? usualRate() : options.bitrate) || 1000000000, tries = options.tries || 0
  const isLive = item.Type === 'TvChannel'
  const start = isLive ? 0 : options.from != null ? options.from : startOf(item)
  const ask = async (extra) => {
    const answer = await client.playbackInfo(item.Id, Object.assign({
      UserId: client.user, MaxStreamingBitrate: limit, StartTimeTicks: Math.round(start * TICKS), MediaSourceId: options.source || null, SubtitleStreamIndex: -1, MaxAudioChannels: prefs.audioChannels || undefined,
      DeviceProfile: deviceProfile(can, limit), EnableDirectPlay: tries < 1, EnableDirectStream: tries < 2, EnableTranscoding: true, AllowVideoStreamCopy: tries < 2, AllowAudioStreamCopy: true, AutoOpenLiveStream: true,
    }, extra))
    if (answer.ErrorCode) throw new Error({ NotAllowed: 'You don’t have permission to play this.', RateLimitExceeded: 'The server is streaming to as many devices as it allows.' }[answer.ErrorCode] || 'The server can’t play this.')
    if (!answer.MediaSources || !answer.MediaSources.length) throw new Error('The server can’t play this.')
    // Some servers return the whole list even when one version was requested.
    const wanted = extra.MediaSourceId || options.source
    const source = wanted ? answer.MediaSources.find((x) => x.Id === wanted) : answer.MediaSources[0]
    if (!source) throw new Error('That version is no longer available.')
    return { answer, source }
  }
  const [first, full] = await Promise.all([ask({ AudioStreamIndex: options.audio }), client.item(item.Id).catch(() => item)])
  let { answer, source } = first
  // Asked how to play a file, some servers name the first track the TV can read, whatever its language. The title itself has the right one.
  const itself = (full.MediaSources || []).find((x) => x.Id === source.Id) || source
  const streams = (type) => (source.MediaStreams || []).filter((x) => x.Type === type)
  const video = streams('Video')[0]
  const chosen = chooseTracks(item, itself, streams('Audio'), streams('Subtitle'), can.audio, options), { audio } = chosen
  let { subtitle } = chosen
  // Dolby Vision without an HDR10 picture under it comes out green and purple.
  const isOnlyDolbyVision = video && video.DvProfile === 5
  const needs = { MediaSourceId: source.Id }
  // Unless it's told which sound it is, the server only looks at those the file marks as its default, and there may be none.
  const isUnfit = audio && source.SupportsDirectPlay && ((prefs.audioChannels && audio.Channels > prefs.audioChannels) || !can.audio.split(',').includes(String(audio.Codec).toLowerCase()))
  if (audio && (audio.Index !== source.DefaultAudioStreamIndex || isUnfit)) needs.AudioStreamIndex = audio.Index
  const isDrawn = !!subtitle && !!options.isDrawn, canRead = subtitle && !isDrawn && (isText(subtitle) || (isPGS(subtitle) && canReadFile(source) && !subtitle.IsExternal))
  // A subtitle nobody chose isn't worth making the server draw it into every frame.
  if (subtitle && !canRead) { if (options.subtitle != null) needs.SubtitleStreamIndex = subtitle.Index; else subtitle = null }
  // The server would only offer text as a file. It draws what the profile says this TV has no use for.
  const draw = () => Object.assign(needs, { SubtitleStreamIndex: subtitle.Index, EnableDirectPlay: false, AlwaysBurnInSubtitleWhenTranscoding: true, DeviceProfile: deviceProfile(can, limit, prefs, true) })
  if (isDrawn) draw()
  if (isOnlyDolbyVision) Object.assign(needs, { EnableDirectPlay: false, EnableDirectStream: false, AllowVideoStreamCopy: false })
  const isConverted = () => !source.SupportsDirectPlay || tries > 0 || isOnlyDolbyVision
  const drawsAnyway = () => prefs.burnInSubtitles && !!subtitle && needs.SubtitleStreamIndex == null && isConverted()
  if (drawsAnyway()) draw()
  if (Object.keys(needs).length > 1) ({ answer, source } = await ask(needs))
  // Another sound can be what it takes for the server to convert it.
  if (drawsAnyway()) ({ answer, source } = await ask(draw()))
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

/** Where to start: a little before the place it was left at, for those who like that. Something that's nearly over starts again. */
export function startOf(item) {
  const at = text.place(item), all = text.seconds(item)
  return all && at > all - 15 ? 0 : Math.max(0, at - prefs.resumeRewind)
}

// Telling the server

export function report(session, kind, { time, isPaused }) {
  const { client } = app
  if (!client) return Promise.resolve()
  const body = {
    ItemId: session.item.Id, MediaSourceId: session.source.Id, PlaySessionId: session.id, LiveStreamId: session.source.LiveStreamId, PositionTicks: Math.round(time * TICKS),
    IsPaused: isPaused, IsMuted: volume.isMuted(), CanSeek: !session.isLive, VolumeLevel: volume.level(), AudioStreamIndex: session.audio ? session.audio.Index : null, SubtitleStreamIndex: session.subtitle && !session.subtitle.localLines ? session.subtitle.Index : -1,
    PlayMethod: session.method, PlaybackRate: session.speed || 1, RepeatMode: session.repeat || 'RepeatNone', EventName: kind === 'progress' ? (isPaused ? 'pause' : 'timeupdate') : undefined,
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
  if (item.Type === 'TvChannel') { const list = await app.client.channels(), at = list.findIndex((x) => x.Id === item.Id); return { list, before: list[at - 1] || null, after: list[at + 1] || null } }
  if (item.Type !== 'Episode' || !item.SeriesId) return { before: null, after: null }
  const all = (await app.client.episodes(item.SeriesId)).filter((x) => x.LocationType !== 'Virtual')
  return Object.assign({ list: all }, around(all, item))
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
