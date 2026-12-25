// The music a title comes with, played quietly while its page is open.
import { settings } from '../state/preferences'

let sound: HTMLAudioElement | null = null, playing: string | null = null
/** Going from one title to another, the last one's music is still fading out while the next one's fades in. */
const fading = new WeakMap<HTMLAudioElement, number>()
function fade(element: HTMLAudioElement, to: number, done?: () => void) {
  clearInterval(fading.get(element))
  // An iPhone keeps the volume where it is, so it's over after as many steps as it would have taken.
  let left = Math.ceil(Math.abs(to - element.volume) / 0.04)
  const timer = window.setInterval(() => {
    const next = element.volume + Math.sign(to - element.volume) * 0.04
    if (--left <= 0 || Math.abs(to - next) <= 0.04) { element.volume = to; clearInterval(timer); done?.() } else element.volume = Math.min(1, Math.max(0, next))
  }, 40)
  fading.set(element, timer)
}
export function playTheme(url: string) {
  if (playing === url) return
  stopTheme()
  const made = sound = new Audio(url)
  playing = url
  made.volume = 0
  // A browser may want a click first, and then there's no music.
  made.play().then(() => { if (sound === made) fade(made, settings.peek().backdropMusicVolume / 100) }, () => {})
}
export function stopTheme() {
  const old = sound
  if (!old) return
  sound = playing = null
  fade(old, 0, () => { old.pause(); old.removeAttribute('src'); old.load() })
}
