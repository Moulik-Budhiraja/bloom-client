// How things come, go and move. Opacity and transforms only, which the TV animates by itself while it does other work.

const EASE = 'cubic-bezier(.22,.61,.36,1)'
/** While a button is held each step starts before the last one ends. A flatter curve keeps the speed even then. */
const HELD = 'cubic-bezier(.25,.46,.45,.94)'
/** A whole screen at once also gets going gently. */
const FAR = 'cubic-bezier(.4,.1,.15,1)'
let isHeld = false
export function hold(is) { isHeld = is }

/** Fades something in that was just put on the screen. */
export function arrive(el, ms = 260) {
  if (el.leaving) { clearTimeout(el.leaving.timer); if (el.leaving.fade) el.leaving.fade.cancel(); el.leaving = null }
  if (el.animate && ms) el.animate([{ opacity: 0 }, { opacity: 1 }], { duration: ms, easing: 'ease-out' })
  return el
}
/** Fades something out and then takes it away. With `isUnder` something else fades in over it, and it only has to stay that long. */
export function depart(el, ms = 160, isUnder) {
  if (!el.animate) return el.remove()
  el.style.pointerEvents = 'none'
  const fade = isUnder ? null : el.animate([{ opacity: 1 }, { opacity: 0 }], { duration: ms, easing: 'ease-out', fill: 'forwards' })
  // It may come back before or after it's gone.
  el.leaving = { fade, timer: setTimeout(() => el.remove(), ms) }
}

/** Moves something to a place. The way there is eased by its style, and takes longer when it's far. */
export function move(el, x, y, isFar) {
  const { style } = el
  if (isFar != null) style.transitionDuration = isFar ? '.42s' : ''
  const curve = isFar ? FAR : isHeld ? HELD : EASE
  if (el.curve !== curve) { el.curve = curve; style.transitionTimingFunction = curve }
  style.webkitTransform = style.transform = `translate3d(${x}px,${y}px,0)`
}

/** Runs `then` once a picture can be drawn at once, so that it never fades in while it's still empty. */
export function decoded(image, then) { if (image.decode) image.decode().then(then, then); else then() }

let quietUntil = 0, due = [], timer = 0
/** While a page comes in, pictures wait: the TV has enough to do. */
export function quiet(ms) { quietUntil = Date.now() + ms }
/** Shows pictures that are here at about the same time together, instead of one after the other. */
export function together(show) {
  due.push(show)
  if (!timer) timer = setTimeout(() => { timer = 0; const all = due; due = []; requestAnimationFrame(() => all.forEach((x) => x())) }, Math.max(70, quietUntil - Date.now()))
}
