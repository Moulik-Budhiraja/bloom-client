// What the keyboard does outside of text fields.
import { computed } from '@preact/signals'
import { playback } from '../player/playback'
import { closeBook, closePhoto, closeTrailer, book, dismissNotice, go, notice, photo, selection, trailer } from '../state/app'
import { client } from '../state/accounts'
import { back, canGoBack, route } from '../state/router'
import { menu } from './menu'

/** What lies over the pages takes the keys before anything else does. It says whether a key meant something to it. */
type Handler = (event: KeyboardEvent) => boolean
const handlers: Handler[] = []
export function takeKeys(handler: Handler) {
  handlers.push(handler)
  return () => { const at = handlers.indexOf(handler); if (at >= 0) handlers.splice(at, 1) }
}
const isAsking = computed(() => !!notice.value && (notice.value.answers.length > 0 || !!notice.value.placeholder))
const isTyping = (event: KeyboardEvent) => event.target instanceof HTMLElement && (event.target.isContentEditable || event.target.tagName === 'TEXTAREA' || (event.target instanceof HTMLInputElement && !['checkbox', 'radio', 'range', 'button'].includes(event.target.type)))
/** Space and Return press the button that the keyboard is on. */
const isOnButton = (event: KeyboardEvent) => (event.key === ' ' || event.key === 'Enter') && event.target instanceof Element && event.target.matches('button:focus-visible, a:focus-visible, [role=slider]:focus-visible')

function press(event: KeyboardEvent): boolean {
  if (event.isComposing || menu.value) return false
  if (event.key === 'Escape' && isAsking.value) { dismissNotice(); return true }
  if (event.metaKey || event.ctrlKey || event.altKey) return false
  if (isTyping(event) || isOnButton(event)) { if (event.key !== 'Escape') return false }
  const top = handlers.at(-1)
  if (top) return top(event)
  switch (event.key) {
    case 'Escape':
      if (selection.value.length) { selection.value = []; return true }
      if (trailer.value) { closeTrailer(); return true }
      if (photo.value) { closePhoto(); return true }
      if (book.value) { closeBook(); return true }
      if (client.value && canGoBack.value) { back(); return true }
      return false
    case '/': if (!client.value || route.value.page === 'search') return false; go({ page: 'search' }); return true
    case ' ': if (!playback.isActive.value) return false; playback.toggle(); return true
    default: return false
  }
}
export function startKeys() {
  addEventListener('keydown', (event) => { if (!event.defaultPrevented && press(event)) event.preventDefault() })
  // A button that was clicked keeps the keyboard, and the next key would then light it up or press it again.
  addEventListener('click', (event) => { const on = document.activeElement; if (event.detail > 0 && on instanceof HTMLElement && on !== document.body && on.matches('button, a, [role=slider]') && event.target instanceof Node && on.contains(event.target)) on.blur() })
}
