// Everything a finger can do to the picture: a tap shows the controls, two taps on a side skip and more taps add to it,
// holding plays faster, pinching fills or fits the screen, sliding across seeks and swiping down in the middle closes.
import { settings } from '../state/preferences'
import { FITS, close, controls, speedText, type Side } from './controls'
import { playback } from './playback'
import { follow } from './previews'

const HOLD = 500, SLOP = 10
interface Finger { x: number; y: number; startX: number; startY: number; onButton: boolean }

export function followFingers(surface: HTMLElement) {
  // The middle button lies over the picture. A swipe can start on either one.
  const player = surface.parentElement!
  const fingers = new Map<number, Finger>()
  let isTap = false, holdTimer = 0, tapTimer = 0, rushes = false
  let slide: { from: number } | null = null, pinch: number | null = null
  let level: { side: Side; from: number } | null = null, brightness = 100
  let swipe: { at: number; bottom: number } | null = null
  let lastTap: { side: Side | null; at: number } | null = null, skipped = 0
  /** Whether the controls were there before the first of two taps. */
  let wasVisible = false
  const isAsking = () => !!playback.error.value || playback.asksStillWatching.value
  const canClose = () => !controls.isLocked.value && !controls.tray.value && !controls.isScrubbing.value && !isAsking()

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
    swipe = null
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
    swipe = null
    clearTimeout(holdTimer)
    const target = event.target === surface ? surface : (event.target as Element).closest('.transport .center, .middle .start')
    if (!target) return
    const { clientX: x, clientY: y } = event
    target.setPointerCapture(event.pointerId)
    fingers.set(event.pointerId, { x, y, startX: x, startY: y, onButton: target !== surface })
    isTap = fingers.size === 1
    if (!isTap) {
      level = null
      pressedAt = performance.now()
      if (!slide && fingers.size === 2) pinch = distance()
      return
    }
    if (target === surface) holdTimer = window.setTimeout(hold, HOLD)
    const inMiddle = Math.abs(x - surface.clientWidth / 2) <= surface.clientWidth / 4 && Math.abs(y - surface.clientHeight / 2) <= surface.clientHeight * .3
    if (event.pointerType === 'touch' && event.isPrimary && inMiddle && canClose()) swipe = { at: event.timeStamp, bottom: y }
  }
  const move = (event: PointerEvent) => {
    const finger = fingers.get(event.pointerId)
    if (!finger) return
    finger.x = event.clientX
    finger.y = event.clientY
    const across = finger.x - finger.startX, along = finger.y - finger.startY
    const moved = Math.hypot(across, along) >= SLOP
    if (swipe && (finger.y < swipe.bottom - SLOP || (moved && along < Math.abs(across)))) swipe = null
    if (swipe) swipe.bottom = Math.max(swipe.bottom, finger.y)
    if (slide) {
      // Ten minutes from edge to edge, so that a scene can be found by hand. The line below covers the rest.
      const to = Math.min(playback.duration.value, Math.max(0, slide.from + across / surface.clientWidth * Math.min(600, playback.duration.value)))
      if (to !== controls.slideTime.value) follow(to)
      controls.slideTime.value = to
      return
    }
    if (level) { adjust(level, along); return }
    if (!isTap || fingers.size > 1 || !moved) return
    isTap = false
    clearTimeout(holdTimer)
    if (finger.onButton) { pressedAt = performance.now(); return }
    // The edges belong to the system.
    const isAtEdge = finger.startY < 30 || finger.startY > surface.clientHeight - 30
    if (isAtEdge || controls.isLocked.value || controls.tray.value || isAsking()) return
    if (Math.abs(across) <= Math.abs(along)) {
      if (swipe || !settings.value.slidesLevels) return
      const side = finger.startX < surface.clientWidth / 2 ? 'left' : 'right'
      if (side === 'right' && !playback.canSetVolume) return
      level = { side, from: side === 'left' ? brightness : settings.value.volume }
      return adjust(level, along)
    }
    if (playback.isLive.value || !playback.duration.value) return
    // It counts from here, so that the first bit of the way doesn't make it jump.
    finger.startX = finger.x
    slide = { from: playback.now() }
    controls.slideTime.value = slide.from
    controls.isScrubbing.value = true
    controls.wake()
  }
  // A page can dim its own picture, never the rest of the display.
  function adjust({ side, from }: { side: Side; from: number }, moved: number) {
    const value = Math.max(0, Math.min(100, Math.round(from - moved / 3)))
    if (side === 'left') {
      brightness = Math.max(5, value)
      const stage = player.querySelector<HTMLElement>('.stage')
      if (stage) stage.style.filter = brightness === 100 ? '' : `brightness(${brightness}%)`
      controls.flash(`Brightness ${brightness}%`, side)
    } else {
      playback.setVolume(value)
      controls.flash(`Volume ${value}%`, side)
    }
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
    level = null
    const drop = event.clientY - finger.startY, across = Math.abs(event.clientX - finger.startX)
    if (Math.hypot(across, drop) >= SLOP) isTap = false
    if (finger.onButton && !isTap) pressedAt = performance.now()
    if (swipe) {
      const { at, bottom } = swipe
      swipe = null
      // A quick flick can finish between two frames. A slower drag needs to cover more of the screen.
      const far = Math.min(96, Math.max(52, surface.clientHeight * .12))
      const quick = drop >= 36 && drop >= (event.timeStamp - at) * .6
      if (event.type === 'pointerup' && canClose() && event.clientY >= bottom - SLOP && drop > across * 1.4 && (drop >= far || quick)) {
        pressedAt = performance.now()
        clearTimeout(tapTimer)
        return close()
      }
    }
    if (rushes) { rushes = false; playback.rush(null); return }
    if (slide) {
      const target = controls.slideTime.value
      slide = null
      controls.isScrubbing.value = false
      controls.wake()
      const slack = Math.min(4, 1.5 * Math.min(600, playback.duration.value) / surface.clientWidth)
      if (target != null && event.type !== 'pointercancel') playback.seek(target, slack)
      // It stays at the new place until the video gets there.
      let rounds = 0
      const wait = setInterval(() => { if (++rounds > 20 || Math.abs(playback.now() - (target ?? 0)) < 1 + slack) { clearInterval(wait); if (controls.slideTime.value === target) controls.slideTime.value = null } }, 100)
      return
    }
    if (isTap && !finger.onButton && event.type !== 'pointercancel') { isTap = false; tap(event.clientX) }
  }
  // A tap on the picture can bring up a button under the finger. Neither that tap nor a drag should click it.
  let pressedAt = -Infinity
  const ignoresClick = () => performance.now() - pressedAt < 2000
  const pressed = (event: PointerEvent) => { pressedAt = event.pointerType !== 'mouse' && event.target === surface ? performance.now() : -Infinity }
  const swallow = (event: TouchEvent) => { if (event.cancelable && (event.target === surface || ignoresClick())) event.preventDefault() }
  // On a busy iPhone that can come too late, and the click arrives all the same.
  const clicked = (event: MouseEvent) => { if (event.detail > 0 && ignoresClick()) { event.preventDefault(); event.stopPropagation() } }
  player.addEventListener('touchend', swallow, { passive: false })
  addEventListener('pointerdown', pressed, true)
  addEventListener('click', clicked, true)
  const events = [['pointerdown', down], ['pointermove', move], ['pointerup', up], ['pointercancel', up]] as const
  for (const [name, run] of events) player.addEventListener(name, run)
  return () => { player.removeEventListener('touchend', swallow); removeEventListener('pointerdown', pressed, true); removeEventListener('click', clicked, true); for (const [name, run] of events) player.removeEventListener(name, run); clearTimeout(holdTimer); clearTimeout(tapTimer); if (rushes) playback.rush(null) }
}
