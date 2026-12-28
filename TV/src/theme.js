// The music that goes with a title, played quietly while its page is open.
import { prefs } from './preferences.js'

let sound = null, wanted = null

function fade(element, to, done) {
  clearInterval(element.fading)
  // Where the volume can't be changed it's over after as many steps as it would have taken.
  let left = Math.ceil(Math.abs(to - element.volume) / 0.04)
  element.fading = setInterval(() => {
    const next = element.volume + Math.sign(to - element.volume) * 0.04
    if (--left <= 0 || Math.abs(to - next) <= 0.04) { element.volume = to; clearInterval(element.fading); if (done) done() } else element.volume = Math.min(1, Math.max(0, next))
  }, 40)
}

/** `find` gives the address of the music, or nothing. */
export async function playTheme(id, find) {
  if (wanted === id) return
  stopTheme()
  if (!prefs.showBackdropMusic) return
  wanted = id
  const url = await find().catch(() => null)
  if (wanted !== id) return
  if (!url) { wanted = null; return }
  const mine = sound = new Audio(url)
  mine.volume = 0
  mine.play().then(() => { if (sound === mine) fade(mine, prefs.backdropMusicVolume / 100) }, () => {})
}
/** A TV plays one thing at a time, so for a video it ends at once. */
export function stopTheme(isAtOnce) {
  const old = sound
  sound = wanted = null
  if (!old) return
  const end = () => { clearInterval(old.fading); old.pause(); old.removeAttribute('src'); old.load() }
  if (isAtOnce) end(); else fade(old, 0, end)
}
document.addEventListener('visibilitychange', () => { if (document.hidden) stopTheme(true) })
