// How things come, go and move. Opacity and transforms only, which the TV animates by itself while it does other work.

const EASE = 'cubic-bezier(.22,.61,.36,1)'
/** While a button is held each step starts before the last one ends. A flatter curve keeps the speed even then. */
const HELD = 'cubic-bezier(.25,.46,.45,.94)'
/** A whole screen at once also gets going gently. */
const FAR = 'cubic-bezier(.4,.1,.15,1)'
let isHeld = false
export function hold(is) { isHeld = is }

/** Fades something in that was just put on the screen. */
export function arrive(el, ms = 300) {
  if (el.animate) el.animate([{ opacity: 0 }, { opacity: 1 }], { duration: ms, easing: 'ease-out' })
  return el
}
/** Fades something out and then takes it away. */
export function depart(el, ms = 220) {
  if (!el.animate) return el.remove()
  el.style.pointerEvents = 'none'
  el.animate([{ opacity: 1 }, { opacity: 0 }], { duration: ms, easing: 'ease-out', fill: 'forwards' })
  setTimeout(() => el.remove(), ms)
}

/** Moves something to a place. The way there is eased by its style, and takes longer when it's far. */
export function move(el, x, y, isFar) {
  const { style } = el
  if (isFar != null) style.transitionDuration = isFar ? '.55s' : ''
  const curve = isFar ? FAR : isHeld ? HELD : EASE
  if (el.curve !== curve) { el.curve = curve; style.transitionTimingFunction = curve }
  style.webkitTransform = style.transform = `translate3d(${x}px,${y}px,0)`
}

/** Runs `then` once a picture can be drawn at once, so that it never fades in while it's still empty. */
export function decoded(image, then) { if (image.decode) image.decode().then(then, then); else then() }
