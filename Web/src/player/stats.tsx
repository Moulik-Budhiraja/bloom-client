// What's playing, for those who want to know.
import { useEffect, useState } from 'preact/hooks'
import { bitrate } from '../api/format'
import { audioOf, channelLabel, codecLabel, rangeLabel, videoOf } from '../api/item'
import { engine, playback } from './playback'
import { abilities } from './profile'

const NAMES: Record<string, string> = { h264: 'H.264', avc1: 'H.264', hevc: 'HEVC', hvc1: 'HEVC', hev1: 'HEVC', dvh1: 'HEVC', dvhe: 'HEVC', av1: 'AV1', av01: 'AV1', vp9: 'VP9', vp09: 'VP9', vp8: 'VP8', mpeg4: 'MPEG-4', mpeg2video: 'MPEG-2', vc1: 'VC-1' }
const codecName = (codec?: string) => { const plain = codec?.toLowerCase().split('.')[0] ?? ''; return NAMES[plain] ?? plain.toUpperCase() }
/** What the server was asked to make, which is written in the address of its stream. */
const asked = (name: string) => { const url = playback.source.value?.TranscodingUrl; return url ? new URLSearchParams(url.split('?')[1]).get(name)?.split(',') ?? [] : [] }

/** How a browser is told about a kind of video when it's asked what it can do with it. Only the number of bits matters here, and the rest is what most files have. */
export function typeOf(codec: string, bits: number): string | null {
  const isDeep = bits > 8
  return ({ 'H.264': isDeep ? 'avc1.6E0033' : 'avc1.640033', HEVC: isDeep ? 'hvc1.2.4.L153.B0' : 'hvc1.1.6.L153.B0', AV1: isDeep ? 'av01.0.12M.10' : 'av01.0.12M.08', VP9: isDeep ? 'vp09.02.51.10' : 'vp09.00.51.08' } as Record<string, string>)[codec] ?? null
}
const madeCodec = () => { const picture = videoOf(playback.source.value ?? undefined); return playback.method.value === 'Transcode' ? codecName(asked('VideoCodec')[0] ?? picture?.Codec) : codecName(picture?.Codec) }
/** Whether a chip decodes the video or a program does, which costs a battery much more and can stutter. */
async function decoder(): Promise<string | null> {
  const { video } = engine, picture = videoOf(playback.source.value ?? undefined), isMade = playback.method.value === 'Transcode', codec = typeOf(madeCodec(), isMade ? 8 : picture?.BitDepth ?? 8)
  if (!codec || !video.videoWidth) return null
  const isFile = !engine.isFilm && (playback.method.value === 'DirectPlay' || abilities().playsHls)
  const found = await navigator.mediaCapabilities?.decodingInfo({
    type: isFile ? 'file' : 'media-source',
    video: { contentType: `video/${codec.startsWith('vp') ? 'webm' : 'mp4'}; codecs="${codec}"`, width: video.videoWidth, height: video.videoHeight, bitrate: playback.source.value?.Bitrate ?? 8e6, framerate: picture?.RealFrameRate ?? picture?.AverageFrameRate ?? 24 },
  }).catch(() => null)
  return found?.supported ? found.powerEfficient ? 'Hardware' : 'Software' : null
}

function rows(decoding: string | null): [string, string][] {
  const source = playback.source.value ?? undefined, method = playback.method.value, picture = videoOf(source), sound = audioOf(source).find((one) => one.Index === playback.audioIndex.value) ?? audioOf(source)[0], { video } = engine, list: [string, string][] = []
  list.push(['Playing', method === 'DirectPlay' ? 'Original file' : method === 'DirectStream' ? 'Repackaged by the server' : 'Converted by the server'])
  if (video.videoWidth) {
    const codec = madeCodec(), rate = picture?.RealFrameRate ?? picture?.AverageFrameRate
    list.push(['Picture', [`${video.videoWidth} × ${video.videoHeight}`, codec, rate ? `${rate.toLocaleString('en', { maximumFractionDigits: 2 })} fps` : ''].filter(Boolean).join(', ')])
  }
  const range = rangeLabel(picture), isBright = matchMedia('(dynamic-range: high)').matches
  list.push(['Range', !range ? 'SDR' : method === 'Transcode' ? `${range}, shown in SDR` : isBright ? range : `${range}, shown in SDR on this display`])
  if (decoding) list.push(['Decoding', decoding])
  if (sound) {
    const offered = method === 'DirectPlay' ? [] : asked('AudioCodec'), made = offered[0], isSame = !made || offered.includes(sound.Codec?.toLowerCase() ?? '')
    list.push(['Sound', [isSame ? codecLabel(sound) : `${codecLabel(sound)} as ${made.toUpperCase()}`, channelLabel(sound.Channels)].filter(Boolean).join(', ')])
  }
  if (source?.Bitrate) list.push(['Bitrate', bitrate(method === 'Transcode' ? Math.min(source.Bitrate, playback.bitrateLimit.value ?? source.Bitrate) : source.Bitrate)])
  list.push(['Buffered', `${Math.max(0, Math.round(engine.loadedTo - engine.time))} s`])
  const quality = video.getVideoPlaybackQuality?.()
  if (quality) list.push(['Dropped frames', String(quality.droppedVideoFrames)])
  return list
}

export function Stats() {
  const [, look] = useState(0), [decoding, setDecoding] = useState<string | null>(null), url = engine.video.currentSrc, width = engine.video.videoWidth
  useEffect(() => { let isOver = false; decoder().then((found) => { if (!isOver) setDecoding(found) }); return () => { isOver = true } }, [url, width])
  useEffect(() => { const timer = setInterval(() => look((n) => n + 1), 500); return () => clearInterval(timer) }, [])
  return <div class="stats"><dl>{rows(decoding).map(([name, value]) => <><dt key={name}>{name}</dt><dd key={`${name} value`}>{value}</dd></>)}</dl></div>
}
