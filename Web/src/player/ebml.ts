// The parts a Matroska file is made of: every one has a name, a size and what's in it.

export const ID = {
  segment: 0x18538067, seekHead: 0x114d9b74, seekID: 0x53ab, seekPosition: 0x53ac, info: 0x1549a966, scale: 0x2ad7b1, length: 0x4489, tracks: 0x1654ae6b, track: 0xae, number: 0xd7, type: 0x83, codec: 0x86, setup: 0x63a2, frameLength: 0x23e383,
  encodings: 0x6d80, compression: 0x5034, encryption: 0x5035, algorithm: 0x4254, settings: 0x4255,
  video: 0xe0, width: 0xb0, height: 0xba, shownWidth: 0x54b0, shownHeight: 0x54ba, shownUnit: 0x54b2, cropLeft: 0x54cc, cropRight: 0x54dd, cropTop: 0x54bb, cropBottom: 0x54aa, colour: 0x55b0, matrix: 0x55b1, range: 0x55b9, transfer: 0x55ba, primaries: 0x55bb, brightest: 0x55bc, average: 0x55bd, mastering: 0x55d0,
  audio: 0xe1, rate: 0xb5, outputRate: 0x78b5, channels: 0x9f,
  cues: 0x1c53bb6b, cue: 0xbb, cueTime: 0xb3, cueTrack: 0xb7, cueTrackNumber: 0xf7, cueCluster: 0xf1, cueRelative: 0xf0, cueDuration: 0xb2,
  cluster: 0x1f43b675, time: 0xe7, simpleBlock: 0xa3, group: 0xa0, block: 0xa1, duration: 0x9b, reference: 0xfb,
}

export interface Element { id: number; start: number; size: number; /** How long its name and size are. */ head: number }
/** Reads one element's name and size. Gives null when there aren't enough bytes. */
export function element(bytes: Uint8Array, at: number): Element | null {
  const first = bytes[at]
  if (!first) return null
  let idLength = 1
  while (!(first & (0x80 >> (idLength - 1)))) idLength++
  if (idLength > 4 || at + idLength >= bytes.length) return null
  let id = 0
  for (let i = 0; i < idLength; i++) id = id * 256 + bytes[at + i]
  const lead = bytes[at + idLength]
  if (!lead) return null
  let length = 1
  while (!(lead & (0x80 >> (length - 1)))) length++
  if (at + idLength + length > bytes.length) return null
  let size = lead & (0xff >> length), isUnknown = size === (0xff >> length)
  for (let i = 1; i < length; i++) { const byte = bytes[at + idLength + i]; if (byte !== 0xff) isUnknown = false; size = size * 256 + byte }
  return { id, start: at + idLength + length, size: isUnknown ? Infinity : size, head: idLength + length }
}
/** Goes through what's inside part of a file. */
export function* inside(bytes: Uint8Array, from: number, to: number) {
  for (let at = from; at < to;) {
    const one = element(bytes, at)
    if (!one) return
    yield one
    at = one.start + one.size
  }
}
export const within = (bytes: Uint8Array, one: Element) => inside(bytes, one.start, one.start + one.size)
export const number = (bytes: Uint8Array, one: Element) => { let n = 0; for (let i = 0; i < one.size; i++) n = n * 256 + bytes[one.start + i]; return n }
export const fraction = (bytes: Uint8Array, one: Element) => { const view = new DataView(bytes.buffer, bytes.byteOffset + one.start, one.size); return one.size === 8 ? view.getFloat64(0) : one.size === 4 ? view.getFloat32(0) : 0 }
export const words = (bytes: Uint8Array) => new TextDecoder().decode(bytes)
export const data = (bytes: Uint8Array, one: Element) => bytes.slice(one.start, one.start + one.size)

/** Where the big parts of a file are, which its beginning says. Gives null for another kind of file. */
export function layout(bytes: Uint8Array): { base: number; places: Map<number, number> } | null {
  const places = new Map<number, number>(), segment = [...inside(bytes, 0, bytes.length)].find((one) => one.id === ID.segment)
  if (!segment) return null
  const base = segment.start
  for (const one of inside(bytes, base, bytes.length)) {
    if (!places.has(one.id)) places.set(one.id, one.start - one.head)
    if (one.id === ID.cluster) break
    if (one.id !== ID.seekHead || one.start + one.size > bytes.length) continue
    for (const seek of within(bytes, one)) {
      let id = 0, position = -1
      for (const part of within(bytes, seek)) { if (part.id === ID.seekID) id = number(bytes, part); if (part.id === ID.seekPosition) position = number(bytes, part) }
      if (position >= 0 && !places.has(id)) places.set(id, base + position)
    }
  }
  return { base, places }
}

/** How a track's blocks are packed. */
export interface Packing { isZipped: boolean; isEncrypted: boolean; /** Bytes that every block starts with, which were left out of the file. */ prefix: Uint8Array | null }
export function packing(bytes: Uint8Array, entry: Element): Packing {
  const found: Packing = { isZipped: false, isEncrypted: false, prefix: null }
  for (const one of within(bytes, entry)) {
    if (one.id !== ID.encodings) continue
    for (const encoding of within(bytes, one)) for (const part of within(bytes, encoding)) {
      if (part.id === ID.encryption) found.isEncrypted = true
      if (part.id !== ID.compression) continue
      found.isZipped = true
      for (const detail of within(bytes, part)) {
        // 3 stands for leaving out what every block starts with.
        if (detail.id === ID.algorithm && number(bytes, detail) === 3) found.isZipped = false
        if (detail.id === ID.settings) found.prefix = data(bytes, detail)
      }
    }
  }
  return found
}
