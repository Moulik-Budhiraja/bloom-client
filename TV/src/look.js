// How large words are, and how subtitles look.
import { prefs } from './preferences.js'

/** Sizes of words in the stylesheet are in tenths of what they are at 100%, so all of them follow this one. */
export function sizeWords() { document.documentElement.style.fontSize = `${prefs.textSize / 10}px` }

/** Each font with what comes closest to it, for TVs that don't have it. */
const FONTS = {
  '': '"Bloom Subtitles",sans-serif',
  'Helvetica Neue': '"Helvetica Neue",Helvetica,Arimo,Arial,sans-serif',
  'Avenir Next': '"Avenir Next",Avenir,"Nunito Sans",sans-serif',
  Georgia: 'Georgia,Gelasio,serif',
  Verdana: 'Verdana,"DejaVu Sans",sans-serif',
  'Courier New': '"Courier New","Courier Prime",monospace',
}
const round = (n) => Math.round(n * 100) / 100

/** The style of a block of subtitles on a picture of this height. It's the same as on the other devices. */
export function subtitleStyle(height = 1080) {
  const size = height * 0.044 * prefs.subtitleSize / 100, strength = prefs.subtitleOpacity / 100, colour = [1, 3, 5].map((i) => parseInt(prefs.subtitleColor.slice(i, i + 2), 16)), shade = (amount) => `rgba(0,0,0,${round(amount * strength)})`, scale = height / 1080
  return [
    `font-family:${FONTS[prefs.subtitleFont]}`, `font-size:${round(size)}px`, 'line-height:1.28', `font-weight:${prefs.subtitleBold ? 700 : 500}`, `color:rgba(${colour.join()},${round(strength)})`,
    // One dark edge close to the letters, and a softer shade around it.
    `text-shadow:${prefs.subtitleOutline ? `0 0 ${round(2 * scale)}px ${shade(1)},0 0 ${round(5 * scale)}px ${shade(1)},0 ${round(2 * scale)}px ${round(10 * scale)}px ${shade(0.9)}` : 'none'}`,
    prefs.subtitleBackground ? `padding:.12em .4em;border-radius:.16em;background:rgba(0,0,0,${prefs.subtitleBackground / 100})` : '',
  ].filter(Boolean).join(';')
}
/** How far from the bottom of the screen subtitles are while nothing else is there. */
export const subtitlePlace = () => Math.round(70 + 1080 * prefs.subtitlePosition / 100 * 0.6)
