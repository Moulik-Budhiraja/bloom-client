// The media keys, headphone buttons, and what the system shows about what's playing.
import { effect } from '@preact/signals'
import { artistLine, isAudio, subtitle, title } from '../api/item'
import { client } from '../state/accounts'
import { settings } from '../state/preferences'
import { poster } from '../ui/art'
import { playback } from './playback'

const session = typeof navigator === 'undefined' ? undefined : navigator.mediaSession

/** Browsers differ in which buttons they know. */
function handle(action: MediaSessionAction, run: ((details: MediaSessionActionDetails) => void) | null) { try { session?.setActionHandler(action, run) } catch { /* This one doesn't have that button. */ } }

if (session) {
  handle('play', playback.resume)
  handle('pause', playback.pause)
  handle('stop', playback.stop)

  effect(() => {
    const item = playback.item.value, owner = client.value
    if (!item || !playback.isActive.value) { session.metadata = null; return }
    const found = owner && poster(item, owner, 600)?.url
    session.metadata = new MediaMetadata({ title: title(item), artist: isAudio(item) ? artistLine(item) : subtitle(item), album: item.Album ?? item.SeriesName ?? '', artwork: found ? [{ src: new URL(found, location.origin).href }] : [] })
  })
  effect(() => {
    const isSong = playback.isAudio.value, isOn = playback.isActive.value, { skipForward, skipBack } = settings.value
    handle('nexttrack', isOn && playback.hasNext.value ? playback.next : null)
    handle('previoustrack', isOn && (isSong || playback.hasPrevious.value) ? playback.previous : null)
    // There's room for either these or the ones that change track, so songs go without.
    handle('seekforward', isOn && !isSong ? ({ seekOffset }) => playback.skip(seekOffset ?? skipForward) : null)
    handle('seekbackward', isOn && !isSong ? ({ seekOffset }) => playback.skip(-(seekOffset ?? skipBack)) : null)
    handle('seekto', isOn && !playback.isLive.value ? ({ seekTime }) => { if (seekTime != null) playback.seek(seekTime) } : null)
  })
  // Between two songs nothing plays either, but nobody has paused it.
  effect(() => { session.playbackState = !playback.isActive.value ? 'none' : playback.isPaused.value && !playback.isPreparing.value ? 'paused' : 'playing' })

  /** What the system was told last. It counts on from there by itself. */
  let told: { at: number; place: number; rate: number; duration: number; isPaused: boolean } | null = null
  effect(() => {
    const place = playback.position.value, duration = playback.duration.value, rate = playback.speed.value, isPaused = playback.isPaused.value
    if (!playback.isActive.value || playback.isLive.value || !(duration > 0)) { if (told) { told = null; session.setPositionState?.() } return }
    const expected = told && told.place + (told.isPaused ? 0 : (performance.now() - told.at) / 1000 * told.rate)
    if (told && told.rate === rate && told.duration === duration && told.isPaused === isPaused && Math.abs(expected! - place) < 1.5) return
    told = { at: performance.now(), place, rate, duration, isPaused }
    try { session.setPositionState?.({ duration, position: Math.min(place, duration), playbackRate: rate }) } catch { /* It only takes a place that's inside the length. */ }
  })
}
