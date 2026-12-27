// Makes what isn't on the screen yet a little at a time, so that what is on it comes first and nothing waits long for its turn.
import { idle } from '../state/idle'

const soon: (() => void)[] = [], later: (() => void)[] = []
let isWaiting = false
function next() {
  if (isWaiting || !(soon.length || later.length)) return
  isWaiting = true
  idle(() => { isWaiting = false; (soon.shift() ?? later.shift())?.(); next() })
}
/** Runs once it's its turn, after all that are needed `isSoon`. Answers how to do without. */
export function inTurn(run: () => void, isSoon = false): () => void {
  const line = isSoon ? soon : later
  line.push(run)
  next()
  return () => { const at = line.indexOf(run); if (at >= 0) line.splice(at, 1) }
}

const waiting = new Map<Element, () => void>()
let isLooking = false
/** Tells whether something is on the screen as soon as its page is put together, and before anything is drawn. All are looked at in one go, because every look after a change makes the browser lay out the page. */
export function whenSeen(element: Element, run: () => void): () => void {
  waiting.set(element, run)
  if (!isLooking) {
    isLooking = true
    queueMicrotask(() => {
      isLooking = false
      const seen = [...waiting].filter(([one]) => { const { top, bottom } = one.getBoundingClientRect(); return bottom > 0 && top < innerHeight })
      waiting.clear()
      for (const [, run] of seen) run()
    })
  }
  return () => { waiting.delete(element) }
}
