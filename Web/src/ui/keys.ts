// What the keyboard does outside of text fields.
import { computed } from '@preact/signals'
import { useLayoutEffect, useRef } from 'preact/hooks'
import { playback } from '../player/playback'
import { closeBook, closePhoto, closeTrailer, book, dismissNotice, go, libraryChanged, notice, place, visibleLibraries, photo, selection, trailer } from '../state/app'
import { client } from '../state/accounts'
import { useIsActive } from '../state/pages'
import { settings } from '../state/preferences'
import { back, canGoBack } from '../state/router'
import { menu } from './menu'

/** What lies over the pages takes the keys before anything else does. It says whether a key meant something to it. */
type Handler = (event: KeyboardEvent) => boolean
const handlers: Handler[] = []
export function takeKeys(handler: Handler) {
  handlers.push(handler)
  return () => { const at = handlers.indexOf(handler); if (at >= 0) handlers.splice(at, 1) }
}
/** Escape closes the last part opened on the current page before leaving the page. */
const unfolded: (() => void)[] = []
export function onEscape(close: () => void) {
  unfolded.push(close)
  return () => { const at = unfolded.indexOf(close); if (at >= 0) unfolded.splice(at, 1) }
}
export function useUnfolded(isOpen: boolean, close: () => void) {
  const isActive = useIsActive(), latest = useRef(close)
  latest.current = close
  useLayoutEffect(() => {
    if (!isOpen || !isActive) return
    return onEscape(() => latest.current())
  }, [isOpen, isActive])
}
const isAsking = computed(() => !!notice.value && (notice.value.answers.length > 0 || !!notice.value.placeholder))
const isTyping = (event: KeyboardEvent) => event.target instanceof HTMLElement && (event.target.isContentEditable || event.target.tagName === 'TEXTAREA' || (event.target instanceof HTMLInputElement && !['checkbox', 'radio', 'range', 'button'].includes(event.target.type)))
/** Space and Return press the button that the keyboard is on. */
const isOnButton = (event: KeyboardEvent) => (event.key === ' ' || event.key === 'Enter') && event.target instanceof Element && event.target.matches('button:focus-visible, a:focus-visible, [role=slider]:focus-visible')

// A regular tab keeps the browser's find, zoom and tab shortcuts.
function shortcut(event: KeyboardEvent): boolean {
  if (!(event.metaKey || event.ctrlKey) || !client.value || isAsking.value || isTyping(event) || document.querySelector('dialog[open]')) return false
  if (!matchMedia('(display-mode: standalone)').matches && !document.fullscreenElement) return false
  const key = event.key.toLowerCase()
  if (event.shiftKey && key !== '+' && key !== 'p') return false
  if (!event.altKey && !event.shiftKey) {
    if (key === 'f') { go({ page: 'search', focus: true }); return true }
    if (key === ',') { go({ page: 'settings' }); return true }
    if (key === 'r') { libraryChanged(); return true }
    if (key === '[' && canGoBack.value) { back(); return true }
    if (key === '1') { go({ page: 'home' }); return true }
    if (/^[2-9]$/.test(key)) {
      const library = visibleLibraries.value[Number(key) - 2]
      if (!library) return false
      go(place(library))
      return true
    }
  }
  if (!playback.isActive.value) return false
  if (event.altKey) {
    if (!playback.chapters.value.length) return false
    if (key === 'arrowright') { playback.nextChapter(); return true }
    if (key === 'arrowleft') { playback.previousChapter(); return true }
    return false
  }
  if (key === '.') { playback.stop(); return true }
  if (key === 'arrowleft') { playback.goPrevious(); return true }
  if (key === 'arrowright' && playback.hasNext.value) { playback.next(); return true }
  if ((key === 'arrowup' || key === 'arrowdown') && playback.canSetVolume) {
    playback.setVolume(settings.value.volume + (key === 'arrowup' ? 5 : -5))
    return true
  }
  if (key === 'p' && event.shiftKey && playback.isVideo.value && playback.canBeSmall()) { playback.toggleSmall(); return true }
  if (['+', '=', '-', '0'].includes(key) && playback.canChangeSpeed.value) {
    playback.setSpeed(key === '0' ? 1 : playback.speed.value + (key === '-' ? -0.25 : 0.25))
    return true
  }
  return false
}

/** The scrolling page is nested inside a fixed viewport. Without focus the browser scrolls the document instead. */
export function nextScroll(key: string, top: number, height: number, total: number, bar: number) {
  const byPage = Math.max(60, height - bar - 60)
  const end = Math.max(0, total - height)
  const up = key === 'ArrowUp' || key === 'PageUp'
  const by = key === 'PageUp' || key === 'PageDown' ? byPage : 60
  return key === 'Home' ? 0 : key === 'End' ? end : Math.max(0, Math.min(end, top + (up ? -by : by)))
}

function scrollPage(event: KeyboardEvent) {
  if (event.shiftKey || isAsking.value || document.querySelector('dialog[open]')) return false
  if (event.target instanceof Element && event.target.closest('select,input,[role=slider],[role=tablist],[role=listbox],[role=grid]')) return false
  const page = document.querySelector<HTMLElement>('main.front:not([inert]) .scroll')
  if (!page || page.scrollHeight <= page.clientHeight) return false
  const bar = document.querySelector('.bar')?.clientHeight ?? 0
  page.scrollTop = nextScroll(event.key, page.scrollTop, page.clientHeight, page.scrollHeight, bar)
  return true
}

function press(event: KeyboardEvent): boolean {
  if (event.isComposing || menu.value) return false
  if (event.key === 'Escape' && isAsking.value && !(event.target instanceof Element && event.target.closest('dialog[open]'))) { dismissNotice(); return true }
  if (event.metaKey || event.ctrlKey || event.altKey) return shortcut(event)
  if (isTyping(event) || isOnButton(event)) { if (event.key !== 'Escape') return false }
  const top = handlers.at(-1)
  if (top) return top(event)
  switch (event.key) {
    case 'ArrowUp': case 'ArrowDown': case 'Home': case 'End': case 'PageUp': case 'PageDown': return scrollPage(event)
    case 'Escape':
      if (selection.value.length) { selection.value = []; return true }
      if (trailer.value) { closeTrailer(); return true }
      if (photo.value) { closePhoto(); return true }
      if (book.value) { closeBook(); return true }
      if (unfolded.length) { unfolded[unfolded.length - 1](); return true }
      if (client.value && canGoBack.value) { back(); return true }
      return false
    case '/': if (!client.value) return false; go({ page: 'search', focus: true }); return true
    case ' ': if (!playback.isActive.value) return false; playback.toggle(); return true
    default: return false
  }
}
export function startKeys() {
  addEventListener('keydown', (event) => { if (!event.defaultPrevented && press(event)) event.preventDefault() })
  // A button that was clicked keeps the keyboard, and the next key would then light it up or press it again.
  addEventListener('click', (event) => { const on = document.activeElement; if (event.detail > 0 && on instanceof HTMLElement && on !== document.body && on.matches('button, a, [role=slider]') && event.target instanceof Node && on.contains(event.target)) on.blur() })
}
