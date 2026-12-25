// Everything a finger can do to the picture: a tap shows the controls, two taps on a side skip and more taps add to it,
// holding plays faster, pinching fills or fits the screen, and sliding across looks through the video.
import { settings } from '../state/preferences'
import { FITS, controls, speedText, type Side } from './controls'
import { playback } from './playback'
import { follow } from './previews'

const HOLD = 500, SLOP = 10
interface Finger { x: number; y: number; startX: number; startY: number }

export function followFingers(surface: HTMLElement) {
  const fingers = new Map<number, Finger>()
  let isTap = false, holdTimer = 0, tapTimer = 0, rushes = false
  let slide: { from: number } | null = null, pinch: number | null = null
  let lastTap: { side: Side | null; at: number } | null = null, skipped = 0
  /** Whether the controls were there before the first of two taps. */
  let wasVisible = false
  const isAsking = () => !!playback.error.value || playback.asksStillWatching.value

  const toggle = () => { if (controls.isVisible.value) controls.hide(); else controls.wake() }

  function tap(x: number) {
    if (isAsking()) return
    if (controls.isLocked.value) return controls.flash('Hold to unlock')
    if (controls.tray.value) return controls.close()
    const from = x - surface.clientWidth / 2, side: Side | null = Math.abs(from) < 50 || playback.isLive.value ? null : from < 0 ? 'left' : 'right'
    const isAgain = !!lastTap && lastTap.side === side && performance.now() - lastTap.at < (skipped === 0 ? 300 : 750)
    lastTap = { side, at: performance.now() }
    clearTimeout(tapTimer)
    if (side && isAgain) {
      if (skipped === 0 && !wasVisible) controls.hide()
      const step = side === 'left' ? -settings.value.skipBack : settings.value.skipForward
      skipped += step
      playback.skip(step)
      return controls.flash(`${skipped < 0 ? '−' : '+'}${Math.abs(skipped)} s`, side)
    }
    skipped = 0
    wasVisible = controls.isVisible.value
    // The controls show at once. Hiding them waits, because a second tap may still follow.
    if (!side || !wasVisible) return toggle()
    tapTimer = window.setTimeout(toggle, 240)
  }

  function hold() {
    isTap = false
    if (controls.isLocked.value) { navigator.vibrate?.(15); return controls.unlock() }
    const speed = settings.value.holdSpeed
    if (isAsking() || controls.tray.value || playback.isPaused.value || !playback.canChangeSpeed.value || playback.speed.value >= speed) return
    rushes = true
    playback.rush(speed)
    controls.hide()
    controls.flash(speedText(speed))
  }

  const distance = () => { const [a, b] = [...fingers.values()]; return Math.hypot(a.x - b.x, a.y - b.y) }
  const down = (event: PointerEvent) => {
    if (event.pointerType === 'mouse') return
    surface.setPointerCapture(event.pointerId)
    fingers.set(event.pointerId, { x: event.clientX, y: event.clientY, startX: event.clientX, startY: event.clientY })
    clearTimeout(holdTimer)
    if (fingers.size === 1) { isTap = true; holdTimer = window.setTimeout(hold, HOLD) } else { isTap = false; if (!slide && fingers.size === 2) pinch = distance() }
  }
  const move = (event: PointerEvent) => {
    const finger = fingers.get(event.pointerId)
    if (!finger) return
    finger.x = event.clientX
    finger.y = event.clientY
    const across = finger.x - finger.startX, along = finger.y - finger.startY
    if (slide) {
      // Ten minutes from edge to edge, so that a scene can be found by hand. The line below covers the rest.
      const to = Math.min(playback.duration.value, Math.max(0, slide.from + across / surface.clientWidth * Math.min(600, playback.duration.value)))
      if (to !== controls.slideTime.value) follow(to)
      controls.slideTime.value = to
      return
    }
    if (!isTap || fingers.size > 1 || Math.hypot(across, along) < SLOP) return
    isTap = false
    clearTimeout(holdTimer)
    // The edges belong to the system.
    const isAtEdge = finger.startY < 30 || finger.startY > surface.clientHeight - 30
    if (Math.abs(across) <= Math.abs(along) || isAtEdge || controls.isLocked.value || controls.tray.value || isAsking() || playback.isLive.value || !playback.duration.value) return
    // It counts from here, so that the first bit of the way doesn't make it jump.
    finger.startX = finger.x
    slide = { from: playback.now() }
    controls.slideTime.value = slide.from
    controls.isScrubbing.value = true
    controls.wake()
  }
  const up = (event: PointerEvent) => {
    const finger = fingers.get(event.pointerId)
    if (!finger) return
    clearTimeout(holdTimer)
    if (pinch != null && fingers.size === 2) {
      const scale = distance() / Math.max(1, pinch)
      pinch = null
      if (!controls.isLocked.value && event.type !== 'pointercancel' && Math.abs(scale - 1) > 0.12) {
        const [fit, name] = FITS[scale > 1 ? 1 : 0]
        playback.fit.value = fit
        controls.flash(name)
      }
    }
    fingers.delete(event.pointerId)
    if (rushes) { rushes = false; playback.rush(null); return }
    if (slide) {
      const target = controls.slideTime.value
      slide = null
      controls.isScrubbing.value = false
      controls.wake()
      if (target != null && event.type !== 'pointercancel') playback.seek(target)
      // It stays at the new place until the video gets there.
      let rounds = 0
      const wait = setInterval(() => { if (++rounds > 20 || Math.abs(playback.now() - (target ?? 0)) < 1) { clearInterval(wait); if (controls.slideTime.value === target) controls.slideTime.value = null } }, 100)
      return
    }
    if (isTap && event.type !== 'pointercancel') { isTap = false; tap(event.clientX) }
  }
  // The controls that a tap brings up are under the finger at once, and the click that the browser makes of the tap would press them.
  const swallow = (event: TouchEvent) => { if (event.cancelable) event.preventDefault() }
  surface.addEventListener('touchend', swallow, { passive: false })
  // On a busy iPhone that can come too late, and the click arrives all the same. One that began on the picture isn't meant for a button.
  let pressedAt = -Infinity
  const pressed = (event: PointerEvent) => { pressedAt = event.pointerType !== 'mouse' && event.target === surface ? performance.now() : -Infinity }
  const clicked = (event: MouseEvent) => { if (event.detail > 0 && performance.now() - pressedAt < 2000) { event.preventDefault(); event.stopPropagation() } }
  addEventListener('pointerdown', pressed, true)
  addEventListener('click', clicked, true)
  const events = [['pointerdown', down], ['pointermove', move], ['pointerup', up], ['pointercancel', up]] as const
  for (const [name, run] of events) surface.addEventListener(name, run)
  return () => { surface.removeEventListener('touchend', swallow); removeEventListener('pointerdown', pressed, true); removeEventListener('click', clicked, true); for (const [name, run] of events) surface.removeEventListener(name, run); clearTimeout(holdTimer); clearTimeout(tapTimer); if (rushes) playback.rush(null) }
}
