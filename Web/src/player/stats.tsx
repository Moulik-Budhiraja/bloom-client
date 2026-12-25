// What's playing, for those who want to know.
import { useEffect, useState } from 'preact/hooks'
import { bitrate } from '../api/format'
import { audioOf, channelLabel, codecLabel, rangeLabel, videoOf } from '../api/item'
import { engine, playback } from './playback'

const NAMES: Record<string, string> = { h264: 'H.264', avc1: 'H.264', hevc: 'HEVC', hvc1: 'HEVC', hev1: 'HEVC', dvh1: 'HEVC', dvhe: 'HEVC', av1: 'AV1', av01: 'AV1', vp9: 'VP9', vp09: 'VP9', vp8: 'VP8', mpeg4: 'MPEG-4', mpeg2video: 'MPEG-2', vc1: 'VC-1' }
const codecName = (codec?: string) => { const plain = codec?.toLowerCase().split('.')[0] ?? ''; return NAMES[plain] ?? plain.toUpperCase() }
/** What the server was asked to make, which is written in the address of its stream. */
const asked = (name: string) => { const url = playback.source.value?.TranscodingUrl; return url ? new URLSearchParams(url.split('?')[1]).get(name)?.split(',') ?? [] : [] }

function rows(): [string, string][] {
  const source = playback.source.value ?? undefined, method = playback.method.value, picture = videoOf(source), sound = audioOf(source).find((one) => one.Index === playback.audioIndex.value) ?? audioOf(source)[0], { video } = engine, list: [string, string][] = []
  list.push(['Playing', method === 'DirectPlay' ? 'Original file' : method === 'DirectStream' ? 'Repackaged by the server' : 'Converted by the server'])
  if (video.videoWidth) {
    const codec = method === 'Transcode' ? codecName(asked('VideoCodec')[0] ?? picture?.Codec) : codecName(picture?.Codec), rate = picture?.RealFrameRate ?? picture?.AverageFrameRate
    list.push(['Picture', [`${video.videoWidth} × ${video.videoHeight}`, codec, rate ? `${rate.toLocaleString('en', { maximumFractionDigits: 2 })} fps` : ''].filter(Boolean).join(', ')])
  }
  const range = rangeLabel(picture), isBright = matchMedia('(dynamic-range: high)').matches
  list.push(['Range', !range ? 'SDR' : method === 'Transcode' ? `${range}, shown in SDR` : isBright ? range : `${range}, shown in SDR on this display`])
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
  const [, look] = useState(0)
  useEffect(() => { const timer = setInterval(() => look((n) => n + 1), 500); return () => clearInterval(timer) }, [])
  return <div class="stats"><dl>{rows().map(([name, value]) => <><dt key={name}>{name}</dt><dd key={`${name} value`}>{value}</dd></>)}</dl></div>
}
