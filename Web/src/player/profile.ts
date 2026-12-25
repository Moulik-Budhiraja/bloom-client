// Tells the server what this browser can play, so that it only changes what it has to.
import { isFirefox, isWebKit } from '../state/device'
import type { Settings } from '../state/preferences'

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
}

let found: Abilities | null = null
export function abilities(): Abilities {
  if (found) return found
  const video = document.createElement('video'), sound = document.createElement('audio')
  // Streams come in pieces through MediaSource, except where the browser reads their list itself.
  const source: typeof MediaSource | undefined = (window as any).ManagedMediaSource ?? window.MediaSource
  const playsHls = isWebKit && !!video.canPlayType('application/vnd.apple.mpegurl')
  const can = (type: string) => !!video.canPlayType(type) && (playsHls || !!source?.isTypeSupported(type))
  const inMp4 = (codec: string) => can(`video/mp4; codecs="${codec}"`), soundInMp4 = (codec: string) => (playsHls ? !!video.canPlayType(`audio/mp4; codecs="${codec}"`) : !!source?.isTypeSupported(`audio/mp4; codecs="${codec}"`))
  const hears = (type: string) => !!sound.canPlayType(type)
  const hevc10 = inMp4('hvc1.2.4.L153.B0'), isBright = matchMedia('(video-dynamic-range: high)').matches || matchMedia('(dynamic-range: high)').matches
  found = {
    h264: inMp4('avc1.640033'), hevc: inMp4('hvc1.1.6.L153.B0'), hevc10, av1: inMp4('av01.0.12M.10'), vp9: can('video/webm; codecs="vp9"') || can('video/webm; codecs="vp09.00.51.08"'),
    dolbyVision: inMp4('dvh1.05.06') && isWebKit,
    // Firefox shows such colours washed out where the screen can't show them.
    hdr: !isFirefox || isBright,
    audio: ['aac', ...[['ac3', 'ac-3'], ['eac3', 'ec-3'], ['opus', 'opus'], ['flac', 'flac'], ['alac', 'alac']].filter(([, codec]) => soundInMp4(codec)).map(([name]) => name)],
    music: [
      { container: 'mp3' }, { container: 'aac' }, { container: 'm4a,m4b,mp4', codec: hears('audio/mp4; codecs="alac"') ? 'aac,alac' : 'aac' },
      ...(hears('audio/flac') ? [{ container: 'flac' }] : []), ...(hears('audio/wav; codecs="1"') ? [{ container: 'wav' }] : []),
      ...(hears('audio/ogg; codecs="opus"') ? [{ container: 'ogg,opus,oga', codec: hears('audio/ogg; codecs="vorbis"') ? 'opus,vorbis' : 'opus' }] : []), ...(hears('audio/webm; codecs="opus"') ? [{ container: 'webm,webma', codec: 'opus,vorbis' }] : []),
    ],
    playsHls,
  }
  return found
}

const TEXT = ['srt', 'subrip', 'ass', 'ssa', 'vtt', 'webvtt', 'mov_text', 'text', 'ttml', 'smi', 'sub']
export const isTextSubtitle = (codec?: string) => TEXT.includes((codec ?? '').toLowerCase())
export const isStyledSubtitle = (codec?: string) => /^(ass|ssa)$/i.test(codec ?? '')
export const isPictureSubtitle = (codec?: string) => /pgs/i.test(codec ?? '')
/** Whether Bloom draws these itself. The rest can only be part of the picture, which the server then has to make anew. */
export const canDraw = (codec?: string) => isTextSubtitle(codec) || isPictureSubtitle(codec)

type Wanted = Pick<Settings, 'hdr' | 'maxHeight' | 'audioChannels'>
/** `bitrate` is the most that may be streamed, or 0 for as much as the file has. */
export function deviceProfile(can: Abilities, bitrate: number, { hdr, maxHeight, audioChannels }: Wanted) {
  const limit = bitrate || 1_000_000_000, about = (Property: string, Condition: string, Value: string | number, IsRequired = false) => ({ Condition, Property, Value: String(Value), IsRequired })
  const video = [can.h264 && 'h264', can.hevc && 'hevc', can.av1 && 'av1'].filter(Boolean).join(), streamed = [can.hevc && 'hevc', 'h264', can.av1 && 'av1'].filter(Boolean).join()
  // Every kind of Dolby Vision but its own has another picture under it, which all others can show.
  const bright = ['HDR10', 'HDR10Plus', 'HLG', 'DOVIWithHDR10', 'DOVIWithHLG', 'DOVIWithSDR', 'DOVIWithHDR10Plus', 'DOVIWithEL', 'DOVIWithELHDR10Plus', 'DOVIInvalid', ...(can.dolbyVision ? ['DOVI'] : [])]
  const ranges = (hdr === 'off' || !can.hdr ? ['SDR', 'DOVIWithSDR'] : ['SDR', ...bright]).join('|')
  const channels = audioChannels || 6
  return {
    Name: 'Bloom', MaxStreamingBitrate: limit, MaxStaticBitrate: limit, MusicStreamingTranscodingBitrate: Math.min(limit, 320_000),
    DirectPlayProfiles: [
      { Type: 'Video', Container: 'mp4,m4v,mov', VideoCodec: video + (can.vp9 ? ',vp9' : ''), AudioCodec: [...can.audio, 'mp3'].join() },
      ...(can.vp9 ? [{ Type: 'Video', Container: 'webm', VideoCodec: ['vp8', 'vp9', can.av1 && 'av1'].filter(Boolean).join(), AudioCodec: 'opus,vorbis' }] : []),
      ...can.music.map(({ container, codec }) => ({ Type: 'Audio', Container: container, AudioCodec: codec })),
    ],
    TranscodingProfiles: [
      { Type: 'Video', Container: 'mp4', VideoCodec: streamed, AudioCodec: can.audio.filter((codec) => codec !== 'alac').join(), Protocol: 'hls', Context: 'Streaming', MaxAudioChannels: String(channels), MinSegments: 1, BreakOnNonKeyFrames: false },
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
      ...(isWebKit ? [{ Type: 'Video', Codec: 'hevc', Container: 'mp4,m4v,mov', Conditions: [about('VideoCodecTag', 'EqualsAny', 'hvc1|dvh1', true)] }] : []),
      ...(maxHeight ? [{ Type: 'Video', Conditions: [about('Width', 'LessThanEqual', Math.round(maxHeight * 16 / 9))] }] : []),
      // A browser plays the first sound of a file and can't be told to take another.
      { Type: 'VideoAudio', Conditions: [about('IsSecondaryAudio', 'Equals', 'false')] },
      ...(audioChannels ? [{ Type: 'VideoAudio', Conditions: [about('AudioChannels', 'LessThanEqual', audioChannels)] }] : []),
    ],
    SubtitleProfiles: [...TEXT, 'pgssub', 'pgs'].map((Format) => ({ Format, Method: 'External' })),
  }
}
