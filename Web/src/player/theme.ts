// The music a title comes with, played quietly while its page is open.
import { settings } from '../state/preferences'

let sound: HTMLAudioElement | null = null, playing: string | null = null, fading = 0
function fade(element: HTMLAudioElement, to: number, done?: () => void) {
  clearInterval(fading)
  fading = window.setInterval(() => {
    const next = element.volume + Math.sign(to - element.volume) * 0.04
    if (Math.abs(to - next) <= 0.04) { element.volume = to; clearInterval(fading); done?.() } else element.volume = Math.min(1, Math.max(0, next))
  }, 40)
}
export function playTheme(url: string) {
  if (playing === url) return
  sound?.pause()
  sound = new Audio(url)
  playing = url
  sound.volume = 0
  // A browser may want a click first, and then there's no music.
  sound.play().then(() => { if (sound && playing === url) fade(sound, settings.peek().backdropMusicVolume / 100) }, () => {})
}
export function stopTheme() {
  const old = sound
  if (!old) return
  sound = playing = null
  fade(old, 0, () => { old.pause(); old.removeAttribute('src'); old.load() })
}
