// What lies over the video: when the controls are there, what's open above the timeline, and what flashes up for a moment.
import { batch, signal } from '@preact/signals'
import { resizeSubtitles, settings } from '../state/preferences'
import { subtitlesOf, trackTitle } from '../api/item'
import type { Embedded } from './renderer'
import { playback, type Fit } from './playback'

export type Tray = 'tracks' | 'timing' | 'look' | 'find' | 'more' | 'browse'
/** Whether the subtitles button opened it. */
export const isAboutTracks = (tray: Tray | null) => !!tray && ['tracks', 'timing', 'look', 'find'].includes(tray)
export type Side = 'left' | 'right'
export const FITS: [Fit, string][] = [['fit', 'Fit'], ['fill', 'Fill'], ['stretch', 'Stretch']]

const isVisible = signal(true), tray = signal<Tray | null>(null), showsStats = signal(false)
const isScrubbing = signal(false)
/** Whether a place on the timeline is being looked at, which its picture and time need the room for. */
const isPeeking = signal(false)
const trayHeight = signal(0)
/** Time that skips have added up to, shown for a moment. A double tap shows it on its own side of the picture. */
const flashed = signal<{ text: string; side?: Side; isOn: boolean } | null>(null)
/** Where a finger sliding across the picture has got to. */
const slideTime = signal<number | null>(null)
/** Ignores touches until it's held down, for watching in bed or handing the phone to a child. */
const isLocked = signal(false)

let hideTimer = 0, flashTimer = 0
/** When another device last steered what's on. It shows what came of that itself, so for a moment nothing here comes up for it. */
let steeredAt = -Infinity
const isSteered = () => performance.now() - steeredAt < 3000
/** The pointer rests on the controls, or the keyboard is in them. */
let isBusy = () => false

function wake() {
  if (isLocked.value) return
  isVisible.value = true
  clearTimeout(hideTimer)
  hideTimer = window.setTimeout(() => { if (tray.value || isScrubbing.value || isBusy()) wake(); else hide() }, settings.value.controlsSeconds * 1000)
}
function hide() { clearTimeout(hideTimer); isVisible.value = false }

function flash(text: string, side?: Side) {
  clearTimeout(flashTimer)
  flashed.value = { text, side, isOn: true }
  flashTimer = window.setTimeout(() => { flashed.value = { text, side, isOn: false }; flashTimer = window.setTimeout(() => { flashed.value = null }, 300) }, 800)
}

export const controls = {
  isVisible, tray, showsStats, isScrubbing, isPeeking, trayHeight, flashed, slideTime, isLocked, wake, hide, flash,
  open: (one: Tray) => { tray.value = one; wake() },
  toggle: (one: Tray) => { tray.value = tray.value === one ? null : one; wake() },
  close: () => { tray.value = null },
  lock: () => batch(() => { tray.value = null; isLocked.value = true; hide(); flash('Hold to unlock') }),
  unlock: () => { isLocked.value = false; wake() },
  /** A new video starts with nothing open. */
  reset: () => batch(() => { tray.value = null; slideTime.value = null; isScrubbing.value = false; isPeeking.value = false; if (!isSteered()) wake() }),
  /** It was paused, by whatever means. */
  paused: () => { if (!isSteered()) wake() },
  steered: () => { steeredAt = performance.now() },
  watchBusy: (look: () => boolean) => { isBusy = look },
}

// MARK: Keys

export function skip(seconds: number) {
  if (playback.isLive.value) return
  playback.skip(seconds)
  flash(`${seconds > 0 ? '+' : '−'}${Math.round(Math.abs(seconds))} s`)
}
function louder(by: number) { playback.setVolume(settings.value.volume + by); flash(`Volume ${Math.round(settings.value.volume)}%`) }
export const speedText = (speed: number) => `${speed.toLocaleString('en', { maximumFractionDigits: 2 })}×`
function faster(by: number) { if (!playback.canChangeSpeed.value) return; playback.setSpeed(playback.speed.value + by); flash(speedText(playback.speed.value)) }
function resize(by: number) { resizeSubtitles(by); flash(`Subtitles ${Math.round(settings.value.subtitleSize)}%`) }
/** Keep a local subtitle ready when the keyboard switches it off. */
export const openedFile = signal<{ name: string; codec: string; url: string; embedded?: Embedded } | null>(null)
export const showsFile = signal(false)
let lastSubtitle: number | null = null
function toggleSubtitles() {
  if (openedFile.value) {
    showsFile.value = !showsFile.value
    return flash(showsFile.value ? openedFile.value.name : 'Subtitles off')
  }
  const now = playback.subtitleIndex.value, all = subtitlesOf(playback.source.value ?? undefined)
  if (now != null) { lastSubtitle = now; playback.selectSubtitle(null); return flash('Subtitles off') }
  const stream = all.find((one) => one.Index === lastSubtitle) ?? all[0]
  if (stream) { playback.selectSubtitle(stream.Index); flash(trackTitle(stream)) }
}
function nextFit() {
  const [fit, name] = FITS[(FITS.findIndex(([one]) => one === playback.fit.value) + 1) % FITS.length]
  playback.fit.value = fit
  flash(name)
}

export function close() { playback.stop() }

/** What the keys do while a video is on. It says whether one meant anything. */
export function pressKey(event: KeyboardEvent): boolean {
  const { key, shiftKey } = event, letter = key.length === 1 ? key.toLowerCase() : key
  if (letter === 'Tab') { wake(); return false }
  if (letter === 'Escape') {
    if (tray.value) controls.close(); else if (playback.isFullScreen.value) playback.goFullScreen(false); else close()
    return true
  }
  if (isLocked.value) return true
  // With a question on the screen, Return and Space answer it and the playback keys wait.
  if (playback.asksStillWatching.value || playback.error.value) {
    if (letter === ' ' || letter === 'Enter') { if (playback.asksStillWatching.value) playback.keepWatching(); else playback.reload() } else if (letter === 'f') playback.toggleFullScreen()
    return true
  }
  switch (letter) {
    case ' ': case 'k': if (!event.repeat) playback.toggle(); wake(); break
    case 'Enter': if (playback.showsUpNext.value) playback.next(); else if (playback.currentSegment.value) playback.skipSegment(); else playback.toggleFullScreen(); break
    case 'ArrowLeft': skip(-(shiftKey ? 60 : settings.value.skipBack)); break
    case 'ArrowRight': skip(shiftKey ? 60 : settings.value.skipForward); break
    case 'ArrowUp': if (!playback.canSetVolume) return false; louder(5); break
    case 'ArrowDown': if (!playback.canSetVolume) return false; louder(-5); break
    case 'j': skip(-10); break
    case 'l': skip(10); break
    case 'f': playback.toggleFullScreen(); break
    case 'm': playback.setMuted(!settings.value.muted); flash(settings.value.muted ? 'Muted' : 'Sound on'); break
    case 'n': playback.next(); break
    case 'p': playback.goPrevious(); break
    case 's': if (playback.currentSegment.value) playback.skipSegment(); break
    case 'c': toggleSubtitles(); break
    case '-': case '_': resize(-10); break
    case '=': case '+': resize(10); break
    case 'i': showsStats.value = !showsStats.value; break
    case 'a': nextFit(); break
    case '.': if (shiftKey) faster(0.25); else playback.step(1); break
    case ',': if (shiftKey) faster(-0.25); else playback.step(-1); break
    case '>': faster(0.25); break
    case '<': faster(-0.25); break
    case ']': playback.nextChapter(); break
    case '[': playback.previousChapter(); break
    default:
      if (/^\d$/.test(letter) && !playback.isLive.value) { playback.seek(playback.duration.value * Number(letter) / 10); wake(); break }
      return false
  }
  return true
}
