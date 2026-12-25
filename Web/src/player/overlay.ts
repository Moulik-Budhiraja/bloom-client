// What everything that's drawn over the picture needs: a place there, and a draw whenever time has moved on.
import type { Rect } from './renderer'

/** Covers the player and hides what reaches past it. It takes no clicks. */
export function layer(host: HTMLElement) {
  const made = document.createElement('div')
  made.setAttribute('aria-hidden', 'true')
  made.style.cssText = 'position:absolute;inset:0;overflow:hidden;pointer-events:none'
  host.append(made)
  return made
}

/** Puts a canvas somewhere, on whole pixels of the screen so that it stays sharp, and gives its size in those. */
export function place(canvas: HTMLCanvasElement, { x, y, width, height }: Rect) {
  const ratio = devicePixelRatio || 1, left = Math.round(x * ratio), top = Math.round(y * ratio)
  const wide = Math.max(1, Math.round((x + width) * ratio) - left), high = Math.max(1, Math.round((y + height) * ratio) - top)
  canvas.style.cssText = `position:absolute;left:${left / ratio}px;top:${top / ratio}px;width:${wide / ratio}px;height:${high / ratio}px`
  return { width: wide, height: high }
}

/** Draws with every frame of the screen while time is passing, and looks now and then whether it does while it isn't. */
export function keepDrawing(isMoving: () => boolean, draw: () => void) {
  let frame = 0, timer = 0
  const stop = () => { cancelAnimationFrame(frame); clearTimeout(timer) }
  const now = () => {
    stop()
    // Before the drawing, which may stop it.
    if (isMoving()) frame = requestAnimationFrame(now); else timer = window.setTimeout(now, 200)
    draw()
  }
  frame = requestAnimationFrame(now)
  return { now, stop }
}
