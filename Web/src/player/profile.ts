// Tells the server what this browser can play, so that it only changes what it has to.
import { audioOf, videoOf } from '../api/item'
import type { MediaSource as Source, MediaStream } from '../api/types'
import { isFirefox, isWebKit } from '../state/device'
import type { Settings } from '../state/preferences'
import { passes, takes } from './film'
import { isMatroska } from './mkv'

export interface Abilities {
  /** Video and sound in files that a browser can open by itself. */
  h264: boolean
  hevc: boolean
  hevc10: boolean
  av1: boolean
  vp9: boolean
  dolbyVision: boolean
  /** Whether colours for bright screens come out right, on a bright screen or not. */
  hdr: boolean
  /** Sound that can go along with a video, the first being what the server makes when it has to. */
  audio: string[]
  /** Files with only sound. */
  music: { container: string; codec?: string }[]
  /** Whether the browser plays the server's streams without help. */
  playsHls: boolean
  /** The sounds a film can have to be played from its own file, which Bloom takes apart for the browser. None where that isn't possible. */
  films: string[]
  /** Those of them that reach the browser as they are. */
  passes: string[]
}

let found: Abilities | null = null
// Streams come in pieces through MediaSource, except where the browser reads their list itself.
const pieces = (): typeof MediaSource | undefined => (window as any).ManagedMediaSource ?? window.MediaSource
function pictures(playsHls: boolean) {
  const video = document.createElement('video'), can = (type: string) => !!video.canPlayType(type) && (playsHls || !!pieces()?.isTypeSupported(type)), inMp4 = (codec: string) => can(`video/mp4; codecs="${codec}"`)
  return {
    h264: inMp4('avc1.640033'), hevc: inMp4('hvc1.1.6.L153.B0'), hevc10: inMp4('hvc1.2.4.L153.B0'), av1: inMp4('av01.0.12M.10'), vp9: can('video/webm; codecs="vp9"') || can('video/webm; codecs="vp09.00.51.08"'),
    dolbyVision: inMp4('dvh1.05.06') && isWebKit,
  }
}
/** Firefox says that it takes a kind of video until it has tried, so after something didn't play the answer can be different. */
export function askAgain() { if (found) Object.assign(found, pictures(found.playsHls)) }
export function abilities(): Abilities {
  if (found) return found
  const video = document.createElement('video'), sound = document.createElement('audio')
  const playsHls = isWebKit && !!video.canPlayType('application/vnd.apple.mpegurl')
  const soundInMp4 = (codec: string) => (playsHls ? !!video.canPlayType(`audio/mp4; codecs="${codec}"`) : !!pieces()?.isTypeSupported(`audio/mp4; codecs="${codec}"`))
  const hears = (type: string) => !!sound.canPlayType(type), isBright = matchMedia('(video-dynamic-range: high)').matches || matchMedia('(dynamic-range: high)').matches
  found = {
    ...pictures(playsHls),
    // Firefox shows such colours washed out where the screen can't show them.
    hdr: !isFirefox || isBright,
    audio: ['aac', ...[['ac3', 'ac-3'], ['eac3', 'ec-3'], ['opus', 'opus'], ['flac', 'flac'], ['alac', 'alac']].filter(([, codec]) => soundInMp4(codec)).map(([name]) => name)],
    music: [
      { container: 'mp3' }, { container: 'aac' }, { container: 'm4a,m4b,mp4', codec: hears('audio/mp4; codecs="alac"') ? 'aac,alac' : 'aac' },
      ...(hears('audio/flac') ? [{ container: 'flac' }] : []), ...(hears('audio/wav; codecs="1"') ? [{ container: 'wav' }] : []),
      ...(hears('audio/ogg; codecs="opus"') ? [{ container: 'ogg,opus,oga', codec: hears('audio/ogg; codecs="vorbis"') ? 'opus,vorbis' : 'opus' }] : []), ...(hears('audio/webm; codecs="opus"') ? [{ container: 'webm,webma', codec: 'opus,vorbis' }] : []),
    ],
    playsHls, films: takes(), passes: takes().filter(passes),
  }
  return found
}

const TEXT = ['srt', 'subrip', 'ass', 'ssa', 'vtt', 'webvtt', 'mov_text', 'text', 'ttml', 'smi', 'sub']
export const isTextSubtitle = (codec?: string) => TEXT.includes((codec ?? '').toLowerCase())
export const isStyledSubtitle = (codec?: string) => /^(ass|ssa)$/i.test(codec ?? '')
export const isPictureSubtitle = (codec?: string) => /pgs/i.test(codec ?? '')
/** Those of DVDs, which the server doesn't send by themselves. */
export const isDvdSubtitle = (codec?: string) => /^(dvd_?sub(title)?|vobsub)$/i.test(codec ?? '')
/** Whether Bloom draws these itself. The rest can only be part of the picture, which the server then has to make anew. */
export const canDraw = ({ Codec, IsExternal }: MediaStream, source: Source) => isTextSubtitle(Codec) || isPictureSubtitle(Codec) || (isDvdSubtitle(Codec) && !IsExternal && isMatroska(source))

const MP4 = 'mp4,m4v,mov'
/** The sounds that Bloom finds in such a file. The rest are left to the browser. */
const IN_MP4 = ['aac', 'ac3', 'eac3']
/** Whether Bloom takes this film apart itself, when it plays with the sound that has this number. The browser opens the rest, and is faster to go wrong: it can't change the sound, and Safari is particular about names. */
export function isRead(source: Source, sound: number | null, { films }: Abilities) {
  const kind = source.Container?.toLowerCase() ?? '', picture = videoOf(source), heard = audioOf(source).find((one) => one.Index === sound), codec = heard?.Codec?.toLowerCase() ?? ''
  if (!films.length || source.Protocol === 'Http' || source.IsInfiniteStream || !/^(h264|hevc|av1)$/i.test(picture?.Codec ?? '') || (heard && !films.includes(codec))) return false
  // Dolby Vision without another picture under it has to go by its own name, which only a file that the browser opens itself can have. Safari doesn't turn a picture that comes in pieces.
  return /mkv|matroska/.test(kind) || (/mp4|mov|m4v/.test(kind) && picture!.VideoRangeType !== 'DOVI' && !picture!.Rotation && (!heard || IN_MP4.includes(codec)))
}
/** Whether the browser plays this sound of a file that it opens itself. It always takes the first one, and shows a film without any sound when it doesn't know that. */
export function isOpened(source: Source, sound: number | null, can: Abilities) {
  const kind = source.Container?.toLowerCase(), sounds = audioOf(source).filter((one) => !one.IsExternal), codec = sounds[0]?.Codec?.toLowerCase()
  if (!kind) return true
  if (sound != null && sounds.length && sounds[0].Index !== sound) return false
  return /webm/.test(kind) ? !codec || /^(opus|vorbis)$/.test(codec) : /mp4|mov|m4v/.test(kind) && (!codec || [...can.audio, 'mp3'].includes(codec))
}
type Wanted = Pick<Settings, 'hdr' | 'maxHeight' | 'audioChannels'>
/** `bitrate` is the most that may be streamed, or 0 for as much as the file has. With `burns` no subtitles are drawn here, and the server has to. */
export function deviceProfile(can: Abilities, bitrate: number, { hdr, maxHeight, audioChannels }: Wanted, burns = false, legacy = false) {
  const limit = bitrate || 1_000_000_000, about = (Property: string, Condition: string, Value: string | number, IsRequired = false) => ({ Condition, Property, Value: String(Value), IsRequired })
  const video = [can.h264 && 'h264', can.hevc && 'hevc', can.av1 && 'av1'].filter(Boolean).join(), streamed = [can.hevc && 'hevc', 'h264', can.av1 && 'av1'].filter(Boolean).join()
  // Every kind of Dolby Vision but its own has another picture under it, which all others can show.
  const bright = ['HDR10', 'HDR10Plus', 'HLG', 'DOVIWithHDR10', 'DOVIWithHLG', 'DOVIWithSDR', 'DOVIWithHDR10Plus', 'DOVIWithEL', 'DOVIWithELHDR10Plus', 'DOVIInvalid', ...(can.dolbyVision ? ['DOVI'] : [])]
  const ranges = (hdr === 'off' || !can.hdr ? ['SDR', 'DOVIWithSDR'] : ['SDR', ...bright]).join('|')
  const channels = audioChannels || 6
  // Files that the browser opens by itself.
  const opened: { Container: string; Codec?: string }[] = can.films.length ? [{ Container: 'webm' }, { Container: MP4, Codec: [...can.audio, 'mp3'].filter((codec) => !can.films.includes(codec) || !IN_MP4.includes(codec)).join() }] : [{ Container: MP4 + ',webm' }]
  return {
    Name: 'Bloom', MaxStreamingBitrate: limit, MaxStaticBitrate: limit, MusicStreamingTranscodingBitrate: Math.min(limit, 320_000),
    DirectPlayProfiles: [
      { Type: 'Video', Container: MP4, VideoCodec: video + (can.vp9 ? ',vp9' : ''), AudioCodec: [...new Set([...can.audio, 'mp3', ...can.films.filter((codec) => IN_MP4.includes(codec))])].join() },
      ...(can.vp9 ? [{ Type: 'Video', Container: 'webm', VideoCodec: ['vp8', 'vp9', can.av1 && 'av1'].filter(Boolean).join(), AudioCodec: 'opus,vorbis' }] : []),
      ...(can.films.length ? [{ Type: 'Video', Container: 'mkv', VideoCodec: video, AudioCodec: can.films.join() }] : []),
      ...can.music.map(({ container, codec }) => ({ Type: 'Audio', Container: container, AudioCodec: codec })),
    ],
    TranscodingProfiles: [
      // Jellyfin 10.8 restarts the clock on a seek through MP4 segments.
      ...(legacy ? [] : [{ Type: 'Video', Container: 'mp4', VideoCodec: streamed, AudioCodec: can.audio.filter((codec) => codec !== 'alac').join(), Protocol: 'hls', Context: 'Streaming', MaxAudioChannels: String(channels), MinSegments: 1, BreakOnNonKeyFrames: false }]),
      // Live TV only comes in this one.
      { Type: 'Video', Container: 'ts', VideoCodec: 'h264', AudioCodec: ['aac', 'mp3', ...can.audio.filter((codec) => /^e?ac3$/.test(codec))].join(), Protocol: 'hls', Context: 'Streaming', MaxAudioChannels: String(channels), MinSegments: 1, BreakOnNonKeyFrames: false },
      { Type: 'Audio', Container: 'mp4', AudioCodec: 'aac', Protocol: 'hls', Context: 'Streaming', MaxAudioChannels: '2', MinSegments: 1, BreakOnNonKeyFrames: false },
    ],
    ContainerProfiles: [],
    CodecProfiles: [
      { Type: 'Video', Codec: 'h264', Conditions: [about('VideoBitDepth', 'LessThanEqual', 8), about('VideoProfile', 'EqualsAny', 'high|main|baseline|constrained baseline|constrained high'), about('VideoLevel', 'LessThanEqual', 52), about('IsInterlaced', 'NotEquals', 'true')] },
      { Type: 'Video', Codec: 'hevc', Conditions: [about('VideoBitDepth', 'LessThanEqual', can.hevc10 ? 10 : 8), about('VideoLevel', 'LessThanEqual', 186), about('VideoRangeType', 'EqualsAny', ranges)] },
      { Type: 'Video', Codec: 'av1', Conditions: [about('VideoRangeType', 'EqualsAny', ranges)] },
      { Type: 'Video', Codec: 'vp9', Conditions: [about('VideoRangeType', 'EqualsAny', ranges)] },
      // Apple's player only takes files whose name for the format is this one.
      ...(isWebKit && !can.films.length ? [{ Type: 'Video', Codec: 'hevc', Container: MP4, Conditions: [about('VideoCodecTag', 'EqualsAny', 'hvc1|dvh1', true)] }] : []),
      // This kind has a name of its own in the file, which only the server gives it.
      ...(can.dolbyVision ? [{ Type: 'Video', Codec: 'hevc', Container: 'mkv', Conditions: [about('VideoRangeType', 'NotEquals', 'DOVI')] }] : []),
      ...(maxHeight ? [{ Type: 'Video', Conditions: [about('Width', 'LessThanEqual', Math.round(maxHeight * 16 / 9))] }] : []),
      // Safari says that it takes this sound, and then only does with two channels.
      ...(isWebKit && can.films.includes('opus') ? [{ Type: 'VideoAudio', Codec: 'opus', Conditions: [about('AudioChannels', 'LessThanEqual', 2)] }] : []),
      // A browser plays the first sound of a file and can't be told to take another.
      ...opened.map((one) => ({ Type: 'VideoAudio', ...one, Conditions: [about('IsSecondaryAudio', 'Equals', 'false')] })),
      // What's decoded here is also mixed here.
      ...(audioChannels ? [...opened, { Container: 'ts' }, { Codec: can.passes.join() }].filter((one) => one.Codec !== '').map((one) => ({ Type: 'VideoAudio', ...one, Conditions: [about('AudioChannels', 'LessThanEqual', audioChannels)] })) : []),
    ],
    SubtitleProfiles: burns ? [] : [...[...TEXT, 'pgssub', 'pgs'].map((Format) => ({ Format, Method: 'External' })), ...(can.films.length ? [{ Format: 'dvdsub', Method: 'Embed', Container: 'mkv' }] : [])],
  }
}
