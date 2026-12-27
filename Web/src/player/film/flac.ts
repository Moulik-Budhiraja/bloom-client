// Packs sound without losing any of it. Every browser takes it this way, and none has to have a decoder for what a film came with.

const CRC8 = new Uint8Array(256), CRC16 = new Uint16Array(256)
for (let i = 0; i < 256; i++) {
  let small = i, large = i << 8
  for (let bit = 0; bit < 8; bit++) { small = small & 0x80 ? small << 1 ^ 0x07 : small << 1; large = large & 0x8000 ? large << 1 ^ 0x8005 : large << 1 }
  CRC8[i] = small
  CRC16[i] = large
}
const RATES: Record<number, number> = { 88200: 1, 176400: 2, 192000: 3, 8000: 4, 16000: 5, 22050: 6, 24000: 7, 32000: 8, 44100: 9, 48000: 10, 96000: 11 }
export const MOST = 4096

/** What a player has to know before the first frame. */
export function about(rate: number, channels: number): Uint8Array {
  const bytes = new Uint8Array(34)
  // Safari takes nothing that says it may have very short frames. A few are shorter than this all the same, and it doesn't mind those.
  bytes.set([MOST >> 8, MOST & 255, MOST >> 8, MOST & 255])
  // The rate has 20 bits, the channels 3 and the size of a sample 5. How long it is and what it sums up to may stay open.
  bytes.set([rate >> 12, rate >> 4 & 255, (rate & 15) << 4 | channels - 1 << 1, 0xf0], 10)
  return bytes
}

class Bits {
  at = 0
  private kept = 0
  private count = 0
  constructor(public bytes: Uint8Array) {}
  /** At most 24 bits at once. */
  put(value: number, bits: number) {
    this.kept = this.kept << bits | value & (1 << bits) - 1
    this.count += bits
    while (this.count >= 8) { this.count -= 8; this.bytes[this.at++] = this.kept >> this.count & 255 }
    this.kept &= (1 << this.count) - 1
  }
  zeros(count: number) { while (count > 16) { this.put(0, 16); count -= 16 } this.put(0, count) }
  fill() { if (this.count) this.put(0, 8 - this.count) }
}

/** Packs 16 bit samples, with a list for every channel. `place` is how many came before. */
export function pack(channels: Int16Array[], place: number, rate: number): Uint8Array {
  const count = channels[0].length, bits = new Bits(new Uint8Array(32 + channels.length * (count * 2 + 16)))
  bits.put(0xfff9, 16)
  bits.put(7, 4); bits.put(RATES[rate] ?? 0, 4)
  bits.put(channels.length - 1, 4); bits.put(4, 3); bits.put(0, 1)
  for (const byte of numbered(place)) bits.put(byte, 8)
  bits.put(count - 1, 16)
  let check = 0
  for (let i = 0; i < bits.at; i++) check = CRC8[check ^ bits.bytes[i]]
  bits.put(check, 8)
  for (const samples of channels) channel(bits, samples)
  bits.fill()
  let sum = 0
  for (let i = 0; i < bits.at; i++) sum = (sum << 8 ^ CRC16[sum >> 8 ^ bits.bytes[i]]) & 0xffff
  bits.put(sum, 16)
  return bits.bytes.slice(0, bits.at)
}

/** Numbers are written like letters in UTF-8, only longer. */
function numbered(n: number): number[] {
  if (n < 128) return [n]
  const rest: number[] = []
  let most = 64
  while (n >= most) { rest.unshift(128 | n % 64); n = Math.floor(n / 64); most /= 2 }
  return [256 - most * 2 | n, ...rest]
}

let work = new Int32Array(MOST), best = new Int32Array(MOST)
/** Writes how far every sample is from where the ones before it point to, which takes far fewer bits than the sample. */
function channel(bits: Bits, samples: Int16Array) {
  const count = samples.length
  let first = true
  for (let i = 1; i < count; i++) if (samples[i] !== samples[0]) { first = false; break }
  if (first) { bits.put(0, 8); bits.put(samples[0], 16); return }
  if (work.length < count) { work = new Int32Array(count); best = new Int32Array(count) }
  let order = 0, least = Infinity
  for (let i = 0; i < count; i++) work[i] = samples[i]
  for (let one = 0; one < 5 && one < count; one++) {
    // Each order is the difference between neighbours of the one before.
    if (one) for (let i = count - 1; i >= one; i--) work[i] -= work[i - 1]
    let sum = 0
    for (let i = 4; i < count; i++) sum += Math.abs(work[i])
    if (sum < least) { least = sum; order = one; best.set(work.subarray(0, count)) }
  }
  const parts = count % 8 || count >> 3 <= order ? 0 : 3, size = count >> parts, start = bits.at, before = { ...bits } as unknown as Bits
  bits.put(8 + order << 1, 8)
  for (let i = 0; i < order; i++) bits.put(samples[i], 16)
  bits.put(0, 2); bits.put(parts, 4)
  for (let part = 0; part < 1 << parts; part++) {
    const from = part ? part * size : order, to = (part + 1) * size
    let sum = 0
    for (let i = from; i < to; i++) sum += best[i] < 0 ? -2 * best[i] - 1 : 2 * best[i]
    let low = 0
    for (let mean = sum / Math.max(1, to - from); mean > 1.4 && low < 14; mean /= 2) low++
    bits.put(low, 4)
    for (let i = from; i < to; i++) {
      const value = best[i] < 0 ? -2 * best[i] - 1 : 2 * best[i]
      bits.zeros(value >> low)
      bits.put(1 << low | value & (1 << low) - 1, low + 1)
      // Noise can take more room this way than as it is.
      if (bits.at - start > count * 2) return plain(Object.assign(bits, before), samples)
    }
  }
}
function plain(bits: Bits, samples: Int16Array) { bits.put(2, 8); for (const one of samples) bits.put(one, 16) }
