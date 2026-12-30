// LG's remote is also a pointer. What it's on gets the focus, a click is OK, holding it is holding OK, and the wheel goes up and down.
import { app, top } from './app.js'

/** The line of a page that something belongs to, and its place in that line. */
export function find(page, target) {
  const line = page.lines.find((x) => x.el.contains(target))
  if (!line) return null
  if (line.cards) { let at = -1; line.cards.forEach((el, i) => { if (el.contains(target)) at = i }); return at < 0 ? null : { line, at } }
  if (line.list) { const at = line.list.findIndex((x) => x.el.contains(target)); return at < 0 ? null : { line, at } }
  return { line, at: null }
}
/** One that's cut off at the side would bring the row along. Under the screen's edge there may only be the words. */
const isInSight = (el) => { const box = el.getBoundingClientRect(), middle = (box.top + box.bottom) / 2; return box.left >= 0 && box.right <= 1920 && middle > 0 && middle < 1080 }

/** Gives something the focus where it is. The page would move away from under the pointer otherwise. */
export function pointAt(page, { line, at }) {
  if (page.line === line && (at == null || line.at === at) && line.hasFocus !== false) return
  page.isPointed = true
  if (at != null) { line.at = at; line.wasHere = true }
  page.focus(line)
  page.isPointed = false
}

export function usePointer(press) {
  let x = -1, y = -1, timer = 0, isHeld = false, wheeled = 0
  const overButtons = (player, target) => {
    for (const [name, buttons] of [['options', player.options], ['prompt', player.promptButtons]]) {
      const at = buttons ? buttons.list.findIndex((b) => b.el.contains(target)) : -1
      if (at >= 0) { buttons.at = at; player.setFocus(name); return true }
    }
    return false
  }
  const on = (name, run) => document.addEventListener(name, run, true)
  on('mousemove', (event) => {
    // It also comes when the page moves under a pointer that stands still.
    if (event.clientX === x && event.clientY === y) return
    x = event.clientX; y = event.clientY
    const { player } = app, page = top()
    app.pressedAt = Date.now()
    if (player) { player.usedAt = Date.now(); if (!player.isShown) player.show('time'); overButtons(player, event.target); return }
    if (!page || page.plays) return
    const found = find(page, event.target)
    // Only pressing brings up the keyboard.
    if (found && found.at != null && isInSight(found.line.cards ? found.line.cards.get(found.at) : found.line.list[found.at].el)) pointAt(page, found)
  })
  on('mousedown', (event) => {
    const page = !app.player && top(), found = page && !page.plays && find(page, event.target)
    isHeld = false
    clearTimeout(timer)
    if (found && found.at != null) timer = setTimeout(() => { if (!found.line.hold) return; isHeld = true; pointAt(page, found); press('hold', 0) }, 550)
  })
  on('click', (event) => {
    clearTimeout(timer)
    if (isHeld) { isHeld = false; return }
    const { player } = app, page = top(), { target } = event
    if (player) {
      if (player.what.contains(target)) return
      player.usedAt = Date.now()
      if (overButtons(player, target)) { press('ok', 0); return }
      const box = player.bar.getBoundingClientRect()
      if (player.isShown && !player.isLive && player.length && Math.abs(event.clientY - (box.top + box.height / 2)) < 30 && event.clientX >= box.left && event.clientX <= box.right) { player.seek((event.clientX - box.left) / box.width * player.length); return }
      player.toggle()
      return
    }
    if (!page || page.plays) return
    const found = find(page, target)
    if (!found) return
    pointAt(page, found)
    // A field takes the click itself, and OK on one that's being typed in would be done with it.
    if (found.at == null) return
    page.isPointed = true
    press('ok', 0)
    page.isPointed = false
  })
  on('wheel', (event) => {
    if (!event.deltaY || Date.now() - wheeled < 160) return
    wheeled = Date.now()
    if (!app.player) press(event.deltaY > 0 ? 'down' : 'up', 0)
  })
}
