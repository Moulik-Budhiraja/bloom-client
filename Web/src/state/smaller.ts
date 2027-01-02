import { Conversion, Input, MATROSKA, MP4, Mp4OutputFormat, Output, QTFF, StreamTarget, UrlSource, WEBM } from 'mediabunny'
import type { Job, Size } from './download-file'

/** Convert as the original arrives, without a temporary copy or any server transcoding. */
export async function convert(job: Job, size: Size, requestInit: RequestInit, write: (data: Uint8Array<ArrayBuffer>, at: number) => void, progress: (share: number) => void) {
  const codec = job.audio?.toLowerCase()
  if (codec === 'ac3' || codec === 'eac3') (await import('@mediabunny/ac3')).registerAc3Decoder()
  if (codec === 'dts') (await import('@mediabunny/dts')).registerDtsDecoder()
  if (codec === 'truehd') (await import('@mediabunny/truehd')).registerTrueHdDecoder()
  const input = new Input({
    source: new UrlSource(job.url, { requestInit, getRetryDelay: (turn) => turn < 4 ? 2 ** turn : null }),
    formats: [MP4, MATROSKA, WEBM, QTFF],
  })
  try {
    const output = new Output({
      format: new Mp4OutputFormat({ fastStart: false }),
      target: new StreamTarget(new WritableStream({ write: ({ data, position }) => write(data, position) }), { chunked: true }),
    })
    const conversion = await Conversion.init({
      input, output, tracks: 'primary', showWarnings: false,
      video: { codec: 'avc', width: size.width, height: size.height, fit: 'contain', bitrate: size.bits, keyFrameInterval: 4, forceTranscode: true },
      audio: { codec: 'aac', numberOfChannels: 2, sampleRate: 48000, bitrate: 160_000 },
    })
    const hasSound = job.audio || await input.getPrimaryAudioTrack()
    if (!conversion.isValid || !conversion.utilizedTracks.some((one) => one.isVideoTrack()) || (hasSound && !conversion.utilizedTracks.some((one) => one.isAudioTrack()))) throw new Error('Missing tracks')
    conversion.onProgress = progress
    await conversion.execute()
  } finally { input.dispose() }
}
