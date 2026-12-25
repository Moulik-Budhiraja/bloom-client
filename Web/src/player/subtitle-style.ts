import type { JSX } from 'preact'
import type { Settings } from '../state/preferences'

/** The fonts for subtitles, under the names that the settings keep, each with what comes closest where it's missing. */
export const SUBTITLE_FONTS: Record<string, string> = {
  '': '"Instrument Sans", system-ui, sans-serif',
  'Helvetica Neue': '"Helvetica Neue", Helvetica, Arial, sans-serif',
  'Avenir Next': '"Avenir Next", Avenir, sans-serif',
  Georgia: 'Georgia, serif',
  Verdana: 'Verdana, sans-serif',
  'Courier New': '"Courier New", Courier, monospace',
}

/** A dark edge close to the letters. The softer shade around it is several on top of one another, because a single one hardly shows over snow. */
const OUTLINE = [2, 2, 5]

interface Place {
  /** The width of the player. An upright one has its picture in a band in the middle, and the subtitles belong right under it. */
  width?: number
  /** The height of the picture for each pixel of its width. */
  shape?: number
  /** The other language, which goes above in a smaller size. */
  isSecond?: boolean
}

/** How a block of subtitles looks in a player of this height. `bottom` is the room under it while the controls are hidden. */
export function subtitleStyle(settings: Settings, height: number, { width = Infinity, shape = 9 / 16, isSecond = false }: Place = {}) {
  const { subtitleSize, subtitleFont, subtitleBold, subtitleColor, subtitleOpacity, subtitleOutline, subtitleBackground, subtitlePosition } = settings
  const usual = Math.max(18, Math.min(height, width * 0.75) * 0.044), size = usual * subtitleSize / 100 * (isSecond ? 0.8 : 1), strength = subtitleOpacity / 100
  const shade = (down: number, blur: number, amount: number) => `0 ${down}px ${blur}px rgba(0, 0, 0, ${amount * strength})`
  const lowest = height * 0.055, band = height > width ? (height - width * shape) / 2 - usual * 3.2 : 0
  return {
    fontFamily: SUBTITLE_FONTS[subtitleFont] ?? `"${subtitleFont}", sans-serif`,
    fontSize: `${size.toFixed(2)}px`,
    fontWeight: subtitleBold ? '700' : subtitleFont ? '500' : '560',
    lineHeight: '1.28',
    color: `${subtitleColor}${Math.round(strength * 255).toString(16).padStart(2, '0')}`,
    textShadow: subtitleOutline ? [...OUTLINE.map((blur) => shade(0, blur, 1)), ...Array(5).fill(shade(2, 14, 0.9))].join() : 'none',
    ...(subtitleBackground > 0 && { padding: '.12em .4em', borderRadius: '.16em', backgroundColor: `rgba(0, 0, 0, ${subtitleBackground / 100})` }),
    bottom: `${Math.round(Math.max(lowest, band) + height * subtitlePosition / 100 * 0.6)}px`,
  } satisfies JSX.CSSProperties
}
