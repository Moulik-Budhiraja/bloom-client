// The songs, and the little noises paper makes. All of it goes through Web Audio, which can fade and knows to the moment where a song is.
import { plain } from './scene.js'

const RATE = 60
/** How hard a song hits at each moment, from 0 to 1, sixty times a second. */
export function beatsOf(samples, rate) {
  const step = Math.floor(rate / RATE), count = Math.floor(samples.length / step), power = new Float32Array(count), beats = new Float32Array(count)
  let low = 0
  for (let i = 0; i < count; i++) {
    let sum = 0
    // Every fourth sample is enough for a drum.
    for (let k = i * step, end = k + step; k < end; k += 4) { low += (samples[k] - low) * 0.08; sum += low * low }
    power[i] = Math.sqrt(sum / (step / 4))
  }
  let peak = 0
  for (let i = 2; i < count; i++) {
    const rise = Math.max(0, power[i] - power[i - 2])
    peak = Math.max(rise, peak * 0.995)
    beats[i] = Math.max(peak > 0.0005 ? rise / peak : 0, beats[i - 1] * 0.88)
  }
  return beats
}
/** Songs come at very different volumes. */
function volumeFor(samples) {
  let sum = 0, count = 0
  for (let i = 0; i < samples.length; i += 32) { sum += samples[i] * samples[i]; count++ }
  const loud = Math.sqrt(sum / Math.max(1, count))
  return loud > 0.001 ? Math.min(2.2, 0.16 / loud) : 1
}

const LOOKUP = 'https://itunes.apple.com/lookup?id=', SEARCH = 'https://itunes.apple.com/search?media=music&entity=song&limit=8&term='

export class Sound {
  constructor() {
    const Context = window.AudioContext || window.webkitAudioContext
    this.songs = new Map()
    this.isMuted = false
    this.now = null
    if (!Context) return
    try { this.context = new Context() } catch (e) { return }
    this.master = this.context.createGain()
    this.master.connect(this.context.destination)
  }
  /** Browsers keep quiet until someone has pressed something. This has to be called right then. */
  unlock() {
    // Or the switch on the side of an iPhone would silence it.
    try { if (navigator.audioSession) navigator.audioSession.type = 'playback' } catch (e) { /* It's only there in Safari. */ }
    if (this.context && this.context.state !== 'running') this.context.resume().catch(() => {})
  }
  get isReady() { return !!this.context && this.context.state === 'running' }
  mute(isMuted) { this.isMuted = isMuted; if (this.context) this.master.gain.setTargetAtTime(isMuted ? 0 : 1, this.context.currentTime, 0.05) }
  pause(isPaused) { if (!this.context || this.isOver) return; const done = isPaused ? this.context.suspend() : this.context.resume(); if (done) done.catch(() => {}) }

  /** Fetches a song. Gives null for one that can't be had. */
  load(song) {
    if (!this.context || !song) return Promise.resolve(null)
    const key = song.id || song.preview || song.title
    if (!this.songs.has(key)) this.songs.set(key, this.fetch(song).catch(() => null))
    return this.songs.get(key)
  }
  async fetch(song) {
    let found = song, bytes
    if (song.preview) bytes = await bytesOf(song.preview).catch(() => null)
    // Apple moves its previews now and then.
    if (!bytes && song.id) { found = Object.assign({}, song, asSong((await answerOf(LOOKUP + song.id).catch(() => ({}))).results)); bytes = found.preview === song.preview ? null : await bytesOf(found.preview).catch(() => null) }
    if (!bytes) { found = await search(song.title); if (!found) return null; bytes = await bytesOf(found.preview) }
    const buffer = await this.context.decodeAudioData(bytes), samples = buffer.getChannelData(0)
    return { song: Object.assign({}, found, { name: nameOf(found.name, song.title) }), buffer, beats: beatsOf(samples, buffer.sampleRate), volume: volumeFor(samples) }
  }

  /** Puts a loaded song on, over the one before. */
  play(record, { fade = 0.7, from = 0 } = {}) {
    if (!this.context || !record) return
    this.stop(fade)
    const { context } = this, source = context.createBufferSource(), gain = context.createGain(), start = context.currentTime, length = record.buffer.duration - from
    source.buffer = record.buffer
    source.connect(gain)
    gain.connect(this.master)
    gain.gain.setValueAtTime(0.0001, start)
    gain.gain.linearRampToValueAtTime(record.volume, start + fade * 0.6)
    gain.gain.setValueAtTime(record.volume, start + Math.max(fade, length - 1.6))
    gain.gain.linearRampToValueAtTime(0.0001, start + length)
    source.start(0, from)
    const mine = this.now = { record, source, gain, start: start - from }
    source.onended = () => { if (this.now === mine) this.now = null }
  }
  stop(fade = 0.5) {
    const { now, context } = this
    this.now = null
    if (!now) return
    const t = context.currentTime
    now.gain.gain.cancelScheduledValues(t)
    now.gain.gain.setTargetAtTime(0, t, fade / 4)
    try { now.source.stop(t + fade) } catch (e) { /* It had ended. */ }
  }
  get left() { return this.now ? this.now.record.buffer.duration - (this.context.currentTime - this.now.start) : 0 }
  /** How hard the song hits right now. */
  get beat() {
    if (!this.now || !this.isReady || this.isMuted) return 0
    return this.now.record.beats[Math.floor((this.context.currentTime - this.now.start) * RATE)] || 0
  }

  tone(pitch, { wait = 0, length = 0.12, volume = 0.12, type = 'square', to } = {}) {
    if (!this.isReady) return
    const { context } = this, source = context.createOscillator(), gain = context.createGain(), start = context.currentTime + wait
    source.type = type
    source.frequency.setValueAtTime(pitch, start)
    if (to) source.frequency.exponentialRampToValueAtTime(to, start + length)
    gain.gain.setValueAtTime(volume, start)
    gain.gain.exponentialRampToValueAtTime(0.0001, start + length)
    source.connect(gain)
    gain.connect(this.master)
    source.start(start)
    source.stop(start + length + 0.02)
  }
  /** A sheet of paper going by. */
  swish(volume = 0.16) {
    if (!this.isReady) return
    const { context } = this
    if (!this.noise) { this.noise = context.createBuffer(1, context.sampleRate / 2, context.sampleRate); const data = this.noise.getChannelData(0); for (let i = 0; i < data.length; i++) data[i] = Math.random() * 2 - 1 }
    const source = context.createBufferSource(), filter = context.createBiquadFilter(), gain = context.createGain(), t = context.currentTime
    source.buffer = this.noise
    filter.type = 'bandpass'
    filter.Q.value = 0.8
    filter.frequency.setValueAtTime(900, t)
    filter.frequency.exponentialRampToValueAtTime(5200, t + 0.28)
    gain.gain.setValueAtTime(0.0001, t)
    gain.gain.linearRampToValueAtTime(volume, t + 0.1)
    gain.gain.exponentialRampToValueAtTime(0.0001, t + 0.34)
    source.connect(filter)
    filter.connect(gain)
    gain.connect(this.master)
    source.start()
    source.stop(t + 0.36)
  }
  thud(volume = 0.3) { this.tone(150, { to: 48, length: 0.16, volume, type: 'sine' }) }
  right() { [523, 659, 784, 1047].forEach((pitch, i) => this.tone(pitch, { wait: i * 0.075, length: 0.22, volume: 0.09, type: 'triangle' })) }
  wrong() { [196, 147].forEach((pitch, i) => this.tone(pitch, { wait: i * 0.14, length: 0.22, volume: 0.09, type: 'sawtooth' })) }
  close() { this.stop(0.2); this.isOver = true; if (this.context) setTimeout(() => this.context.close().catch(() => {}), 250) }
}

async function answerOf(url) { const answer = await fetch(url); if (!answer.ok) throw new Error(String(answer.status)); return answer.json() }
async function bytesOf(url) { const answer = await fetch(url); if (!answer.ok) throw new Error(String(answer.status)); return answer.arrayBuffer() }
/** A song's name without what a shop adds to it, such as which movie it's from. */
export const nameOf = (name, title = '') => {
  const isAbout = /\b(from|soundtrack|version|feat|remaster(ed)?|mix|edit|single|bonus|extended|hidden track)\b/i
  // Some are sold without the space after a colon.
  const spaced = (words) => words.replace(/:(?=[^\s\d])/g, ': '), about = plain(title)
  return spaced(name).replace(/\s*(\([^()]*\)|\[[^\]]*\])|\s+[-–]\s+.*$/g, (part) => (isAbout.test(part) || (about && plain(part).includes(about)) ? '' : part)).trim() || spaced(name)
}
const asSong = (results) => { const one = (results || []).find((x) => x.previewUrl); return one && { id: one.trackId, name: one.trackName, by: one.artistName, preview: one.previewUrl } }
/** A song from the soundtrack of a title that the list doesn't have. */
async function search(title) {
  if (!title) return null
  const { results } = await answerOf(SEARCH + encodeURIComponent(`${title} soundtrack`)), wanted = plain(title)
  return asSong((results || []).filter((x) => plain(x.collectionName).includes(wanted) && /soundtrack|motion picture|score|music from|series/i.test(`${x.collectionName} ${x.primaryGenreName}`))) || null
}
