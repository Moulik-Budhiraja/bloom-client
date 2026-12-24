// The server sends a few letters with each picture that say roughly what it looks like (BlurHash, https://blurha.sh).
// Drawn small and stretched, they stand in for the picture until it's here.
import { h } from './ui.js'

const DIGITS = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz#$%*+,-.:;=?@[]^_{|}~'
const VALUES = {}
for (let i = 0; i < DIGITS.length; i++) VALUES[DIGITS[i]] = i

const toLight = (n) => { const v = n / 255; return v <= 0.04045 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4) }
/** From light, in steps of a thousandth, to what a screen is told. */
const SCREEN = new Uint8ClampedArray(1025)
for (let i = 0; i <= 1024; i++) { const v = i / 1024; SCREEN[i] = Math.round((v <= 0.0031308 ? v * 12.92 : 1.055 * Math.pow(v, 1 / 2.4) - 0.055) * 255) }

const waves = {}
/** How much of each wave there is at each place along a side. */
function wavesFor(size, count) {
  const key = `${size} ${count}`
  if (waves[key]) return waves[key]
  const all = waves[key] = new Float32Array(size * count)
  for (let at = 0; at < size; at++) for (let n = 0; n < count; n++) all[at * count + n] = Math.cos(Math.PI * n * (at + 0.5) / size)
  return all
}

/** The colours of a hash as `size` times `size` dots, or null when it isn't one. */
export function dots(hash, size) {
  if (typeof hash !== 'string' || hash.length < 6) return null
  const number = (from, to) => { let n = 0; for (let i = from; i < to; i++) n = n * 83 + VALUES[hash[i]]; return n }
  const shape = number(0, 1), across = shape % 9 + 1, down = Math.floor(shape / 9) + 1, count = across * down
  if (hash.length !== 4 + 2 * count) return null
  const most = (number(1, 2) + 1) / 166, parts = new Float32Array(count * 3), base = number(2, 6)
  if (!(base >= 0)) return null
  parts[0] = toLight(base >> 16); parts[1] = toLight((base >> 8) & 255); parts[2] = toLight(base & 255)
  const strength = (n) => { const v = (n - 9) / 9; return (v < 0 ? -v * v : v * v) * most }
  for (let i = 1; i < count; i++) {
    const n = number(4 + i * 2, 6 + i * 2)
    parts[i * 3] = strength(Math.floor(n / 361)); parts[i * 3 + 1] = strength(Math.floor(n / 19) % 19); parts[i * 3 + 2] = strength(n % 19)
  }
  const xs = wavesFor(size, across), ys = wavesFor(size, down), line = new Float32Array(across * 3), out = new Uint8ClampedArray(size * size * 4)
  for (let y = 0, to = 0; y < size; y++) {
    line.fill(0)
    for (let j = 0; j < down; j++) for (let k = 0, wave = ys[y * down + j]; k < across * 3; k++) line[k] += parts[j * across * 3 + k] * wave
    for (let x = 0; x < size; x++, to += 4) {
      let r = 0, g = 0, b = 0
      for (let i = 0; i < across; i++) { const wave = xs[x * across + i]; r += line[i * 3] * wave; g += line[i * 3 + 1] * wave; b += line[i * 3 + 2] * wave }
      out[to] = SCREEN[r < 0 ? 0 : r > 1 ? 1024 : (r * 1024) | 0]; out[to + 1] = SCREEN[g < 0 ? 0 : g > 1 ? 1024 : (g * 1024) | 0]; out[to + 2] = SCREEN[b < 0 ? 0 : b > 1 ? 1024 : (b * 1024) | 0]
      out[to + 3] = 255
    }
  }
  return out
}

/** Fewer show as squares when they're stretched. */
const SIZE = 20, spare = [], papers = {}
/** A hash as a small square, for its style to stretch to the shape of the picture. */
export function soft(hash, size = SIZE) {
  const all = dots(hash, size)
  if (!all) return null
  // Making a canvas takes the TV longer than drawing on one, so those of cards that are gone are used again.
  let canvas = size === SIZE && spare.pop()
  if (!canvas) { canvas = h('canvas', 'soft'); canvas.width = canvas.height = size }
  const pen = canvas.getContext('2d'), paper = papers[size] || (papers[size] = pen.createImageData(size, size))
  if (paper) { paper.data.set(all); pen.putImageData(paper, 0, 0) }
  return canvas
}
export function reuse(canvas) { if (canvas.width === SIZE && spare.length < 60) { canvas.remove(); spare.push(canvas) } }
