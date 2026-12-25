// Sizes that grow with the window, so a page reads the same on a laptop and on a large display.
import { computed, effect, signal } from '@preact/signals'
import { canHover } from '../state/device'
import { settings } from '../state/preferences'
import type { Shape } from './art'

const read = () => {
  const page = document.documentElement, style = getComputedStyle(page), safe = (side: string) => parseFloat(style.getPropertyValue(`--safe-${side}`)) || 0
  return { width: page.clientWidth || 1440, height: window.innerHeight || 900, /** What a phone's camera takes from the sides when the phone is turned. */ side: Math.max(safe('left'), safe('right')) }
}
export const size = signal(typeof document === 'undefined' ? { width: 1440, height: 900, side: 0 } : read())

const smallest = canHover ? 15 : 16
export const metrics = computed(() => {
  const { width, height, side } = size.value, cards = settings.value.cardSize / 100, text = settings.value.textSize / 100
  const scaled = (low: number, share: number, high: number) => Math.min(high, Math.max(low, Math.round(width * share)))
  /** A phone, or a window squeezed to a phone's width. */
  const isCompact = width < 640
  const margin = Math.max(side, isCompact ? 20 : scaled(32, 0.036, 88)), room = width - 2 * margin
  const poster = Math.round((isCompact ? 124 : scaled(148, 0.126, 270)) * cards)
  return {
    width, height, isCompact, margin,
    /** Taller than wide, where a film's art fills the top and the text goes under it. */
    isTall: height > width * 1.05,
    gap: isCompact ? 14 : scaled(16, 0.015, 30),
    poster,
    square: Math.round((isCompact ? 160 : scaled(148, 0.126, 270)) * cards),
    wide: Math.round(Math.min(room, (isCompact ? Math.min(320, width * 0.73) : scaled(300, 0.28, 560)) * cards)),
    still: Math.round(Math.min(room, (isCompact ? 216 : scaled(236, 0.204, 420)) * cards)),
    person: isCompact ? 112 : Math.round(poster * 0.8),
    rowSpacing: scaled(30, 0.031, 58),
    gridSpacing: Math.min(44, Math.max(isCompact ? 20 : 26, width * 0.023)),
    body: text * Math.min(19, Math.max(smallest, width * 0.0108)),
    heading: text * Math.min(29, Math.max(smallest + 5, width * 0.016)),
    title: text * Math.min(48, Math.max(30, width * 0.026)),
    nav: text * Math.min(20, Math.max(smallest + 1, width * 0.0102)),
    menu: text * Math.min(22, Math.max(17, width * 0.0112)),
    reading: text * (isCompact ? 18 : Math.min(31, Math.max(20, width * 0.0165))),
    button: Math.min(66, Math.max(50, width * 0.033)),
    buttonText: Math.min(23, Math.max(17, width * 0.012)),
  }
})
export type Metrics = ReturnType<typeof metrics.peek>
export const isCompact = computed(() => metrics.value.isCompact)
export const cardWidth = (shape: Shape, all = metrics.value) => (shape === 'poster' ? all.poster : shape === 'square' ? all.square : all.still)

/** The stylesheet has every one of them under its own name. */
export function startMetrics() {
  let frame = 0
  addEventListener('resize', () => { cancelAnimationFrame(frame); frame = requestAnimationFrame(() => { const now = read(); if (now.width !== size.value.width || now.height !== size.value.height || now.side !== size.value.side) size.value = now }) })
  effect(() => {
    const style = document.documentElement.style
    for (const [name, value] of Object.entries(metrics.value)) if (typeof value === 'number') style.setProperty(`--${name}`, `${Math.round(value * 100) / 100}px`)
    document.documentElement.classList.toggle('compact', metrics.value.isCompact)
    document.documentElement.classList.toggle('tall', metrics.value.isTall)
  })
}
