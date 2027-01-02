import { videoType } from './boxes'
import type { Track } from './matroska'

/** A single key frame from the same bytes the player is about to use. Only opened while looking along the timeline. */
export async function still(video: Track, bytes: Uint8Array): Promise<ImageBitmap | null> {
  const codec = video.setup && videoType(video.codec, video.setup)
  if (!codec || typeof VideoDecoder === 'undefined' || typeof OffscreenCanvas === 'undefined') return null
  let result: ImageBitmap | null = null
  const decoder = new VideoDecoder({
    error() {},
    output(frame) {
      try {
        const width = 360, height = Math.min(640, Math.max(1, Math.round(width * frame.displayHeight / frame.displayWidth)))
        const canvas = new OffscreenCanvas(width, height)
        canvas.getContext('2d')!.drawImage(frame, 0, 0, width, height)
        result = canvas.transferToImageBitmap()
      } catch { /* This device cannot draw the decoded frame. */ } finally { frame.close() }
    },
  })
  try {
    decoder.configure({ codec, description: codec.startsWith('av01') ? undefined : video.setup!.slice() })
    decoder.decode(new EncodedVideoChunk({ type: 'key', timestamp: 0, data: bytes as BufferSource }))
    await decoder.flush()
    return result
  } finally { if (decoder.state !== 'closed') decoder.close() }
}
