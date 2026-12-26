import './setup'
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { addressOf, blurUrl, decode } from '../src/ui/blurhash'

const HASH = 'LEHV6nWB2yk8pyo0adR*.7kCMdnj'
test('a blurred picture has the colours that its few letters stand for', () => {
  const [width, height] = [32, 20], pixels = decode(HASH, width, height)!, at = (x: number, y: number) => [...pixels.subarray((y * width + x) * 4, (y * width + x) * 4 + 4)]
  // What the format's own program makes of the same letters.
  const letters = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz#$%*+,-.:;=?@[]^_{|}~', number = (text: string) => [...text].reduce((sum, one) => sum * 83 + letters.indexOf(one), 0)
  const linear = (value: number) => (value / 255 <= 0.04045 ? value / 255 / 12.92 : ((value / 255 + 0.055) / 1.055) ** 2.4), shown = (value: number) => { const x = Math.max(0, Math.min(1, value)); return Math.trunc((x <= 0.0031308 ? x * 12.92 : 1.055 * x ** (1 / 2.4) - 0.055) * 255 + 0.5) }, square = (value: number) => Math.sign(value) * value * value
  const size = number(HASH[0]), across = size % 9 + 1, down = Math.floor(size / 9) + 1, most = (number(HASH[1]) + 1) / 166, first = number(HASH.slice(2, 6))
  const colors = Array.from({ length: across * down }, (_, i) => { if (!i) return [first >> 16, first >> 8 & 255, first & 255].map(linear); const value = number(HASH.slice(4 + i * 2, 6 + i * 2)); return [Math.floor(value / 361), Math.floor(value / 19) % 19, value % 19].map((one) => square((one - 9) / 9) * most) })
  for (const [x, y] of [[0, 0], [31, 19], [16, 10], [5, 14]]) {
    const wanted = [0, 1, 2].map((c) => shown(colors.reduce((sum, color, i) => sum + color[c] * Math.cos(Math.PI * x * (i % across) / width) * Math.cos(Math.PI * y * Math.floor(i / across) / height), 0)))
    wanted.forEach((value, c) => assert.ok(Math.abs(at(x, y)[c] - value) <= 1, `${at(x, y)} at ${x}, ${y} instead of ${wanted}`))
  }
  assert.equal(at(3, 3)[3], 255)
  assert.equal(decode('LEHV6nWB', 4, 4), null)
  assert.equal(blurUrl(undefined), null)
  // One for a card is smaller, and neither is taken for the other.
  assert.deepEqual([blurUrl(HASH), blurUrl(HASH, 32), blurUrl(HASH)].map((url) => Buffer.from(url!.split(',')[1], 'base64').readInt32LE(18)), [64, 32, 64])
  assert.equal(blurUrl('no hash'), null)
})
test('it is written as a file that every browser reads', () => {
  // Red, green, blue above white, black, gray. Lines end at a multiple of four bytes.
  const pixels = Uint8ClampedArray.from([255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255, 0, 0, 0, 255, 128, 128, 128, 255]), url = addressOf(pixels, 3, 2)
  assert.ok(url.startsWith('data:image/bmp;base64,'))
  const file = Buffer.from(url.split(',')[1], 'base64')
  assert.equal(file.toString('latin1', 0, 2), 'BM')
  assert.deepEqual([file.readUInt32LE(2), file.readUInt32LE(10), file.readInt32LE(18), file.readInt32LE(22), file.readUInt16LE(28)], [file.length, 54, 3, 2, 24])
  assert.deepEqual([...file.subarray(54)], [255, 255, 255, 0, 0, 0, 128, 128, 128, 0, 0, 0, 0, 0, 255, 0, 255, 0, 255, 0, 0, 0, 0, 0])
})
