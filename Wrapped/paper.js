// Cut paper: shapes with crooked edges, words out of single letters, and what else the slides are made of.

export const INK = '#141414', WHITE = '#fff', RED = '#f2452d', YELLOW = '#ffb800', BLUE = '#2a4bff', GREEN = '#0fb57e', PINK = '#ff8ac4'
export const COLORS = [RED, YELLOW, BLUE, PINK, GREEN]
const SVG = 'http://www.w3.org/2000/svg'

export function h(name, className, ...children) {
  const el = document.createElement(name)
  if (className) el.className = className
  for (const child of children) if (child != null && child !== false) el.appendChild(typeof child === 'object' ? child : document.createTextNode(String(child)))
  return el
}
/** Puts something at a place on the slide. */
export function at(el, x, y, w, height) {
  el.style.position = 'absolute'
  el.style.left = `${x}px`
  el.style.top = `${y}px`
  if (w != null) el.style.width = `${w}px`
  if (height != null) el.style.height = `${height}px`
  return el
}

/** The same numbers each time, so a slide that's drawn again after a turn of the phone looks the same. */
export function dice(seed) {
  let n = seed >>> 0
  const roll = () => { n = (n + 0x6d2b79f5) >>> 0; let t = Math.imul(n ^ (n >>> 15), n | 1); t ^= t + Math.imul(t ^ (t >>> 7), t | 61); return ((t ^ (t >>> 14)) >>> 0) / 4294967296 }
  roll.between = (from, to) => from + roll() * (to - from)
  roll.shuffle = (list) => { const all = list.slice(); for (let i = all.length - 1; i > 0; i--) { const k = Math.floor(roll() * (i + 1)); [all[i], all[k]] = [all[k], all[i]] } return all }
  return roll
}

const text = (points) => points.map(([x, y]) => `${x.toFixed(1)},${y.toFixed(1)}`).join(' ')
/** A drawing of `w` by `height`, of `[points, color]` pairs. */
export function drawing(w, height, shapes) {
  const svg = document.createElementNS(SVG, 'svg')
  svg.setAttribute('viewBox', `0 0 ${w} ${height}`)
  svg.setAttribute('class', 'w-paper')
  svg.style.width = `${w}px`
  svg.style.height = `${height}px`
  for (const [points, color, more] of shapes) {
    const shape = document.createElementNS(SVG, 'polygon')
    shape.setAttribute('points', text(points))
    shape.setAttribute('fill', color)
    for (const key of Object.keys(more || {})) shape.setAttribute(key, more[key])
    svg.appendChild(shape)
  }
  return svg
}
/** A strip whose corners don't quite meet the box it's in. */
export const slab = (w, height, roll, slack = Math.min(w, height) * 0.14) => [[roll() * slack, roll() * slack], [w - roll() * slack, roll() * slack], [w - roll() * slack, height - roll() * slack], [roll() * slack, height - roll() * slack]]
export const strip = (w, height, color, roll, slack) => drawing(w, height, [[slab(w, height, roll, slack), color]])
/** What scissors make of a circle. */
export function disc(size, corners, roll, slack = 0.05) {
  const r = size / 2, points = []
  for (let i = 0; i < corners; i++) { const a = (i + roll() * 0.4) / corners * Math.PI * 2, d = r * (1 - roll() * slack); points.push([r + d * Math.cos(a), r + d * Math.sin(a)]) }
  return points
}
/** Points as a clip path, for cutting a picture. */
export const cut = (points, w, height) => `polygon(${points.map(([x, y]) => `${(x / w * 100).toFixed(2)}% ${(y / height * 100).toFixed(2)}%`).join(',')})`
export function clip(el, path) { el.style.webkitClipPath = path; el.style.clipPath = path; return el }
/** A sheet over the whole slide with a hole in it. */
export function frame(w, height, hole, color) {
  const svg = drawing(w, height, []), path = document.createElementNS(SVG, 'path'), out = 2000
  path.setAttribute('d', `M${-out} ${-out}H${w + out}V${height + out}H${-out}Z M${hole.map(([x, y]) => `${x} ${y}`).join('L')}Z`)
  path.setAttribute('fill', color)
  path.setAttribute('fill-rule', 'evenodd')
  svg.appendChild(path)
  return svg
}
/** Stripes from one point outwards. */
export function rays(w, height, x, y, count, color) {
  const svg = drawing(w, height, []), far = w + height
  for (let i = 0; i < count; i++) {
    const a = i / count * Math.PI * 2, b = a + Math.PI / count * 0.94, shape = document.createElementNS(SVG, 'polygon')
    shape.setAttribute('points', text([[x, y], [x + far * Math.cos(a), y + far * Math.sin(a)], [x + far * Math.cos(b), y + far * Math.sin(b)]]))
    shape.setAttribute('fill', color)
    svg.appendChild(shape)
  }
  svg.style.transformOrigin = `${x}px ${y}px`
  return svg
}

/** Big words, each letter cut by itself. A line only breaks between words. `size` is in pixels. */
export function cutout(line, size, roll, { color = INK, wild = 1, step = 45, delay = 0, move = 'stamp', center = false } = {}) {
  const el = h('div', 'w-cutout')
  el.setAttribute('aria-label', line)
  el.style.fontSize = `${size}px`
  el.style.color = color
  if (center) el.style.textAlign = 'center'
  let n = 0
  // “Jr.” doesn't stand alone on a line.
  String(line).replace(/\s+((Jr|Sr)\.?|I{1,3}|IV|V)$/, '\u00a0$1').split(/[^\S\u00a0]+/).forEach((word, i) => {
    if (i) el.appendChild(document.createTextNode(' '))
    const box = h('span', 'w-word')
    box.setAttribute('aria-hidden', 'true')
    for (const letter of Array.from(word)) {
      const inner = h('span', '', letter), one = h('span', `w-${move}`, inner)
      inner.style.transform = `rotate(${(roll.between(-4, 4) * wild).toFixed(2)}deg) scale(${(1 + roll.between(-0.05, 0.05) * wild).toFixed(3)})`
      one.style.animationDelay = `${Math.round(delay + n++ * step)}ms`
      box.appendChild(one)
    }
    el.appendChild(box)
  })
  return el
}
/** Makes words smaller until they fit. */
export function fit(el, w, height, least = 24) {
  let size = parseFloat(el.style.fontSize)
  el.style.width = `${w}px`
  // Letters that are still on their way take up more room than they will.
  el.classList.add('w-measuring')
  const isOver = () => el.scrollWidth > w + 1 || el.scrollHeight > height + 1
  for (let i = 0; i < 40 && size > least && isOver(); i++) { size = Math.max(least, size * 0.94); el.style.fontSize = `${size}px` }
  el.classList.remove('w-measuring')
  return size
}

/** Bits of paper that fly out from a point and fall. */
export function confetti(x, y, count, roll) {
  const el = at(h('div', 'w-confetti'), x, y)
  for (let i = 0; i < count; i++) {
    const bit = h('i'), fall = h('b', '', bit), a = roll.between(-Math.PI, 0), far = roll.between(160, 620)
    bit.style.background = COLORS.concat(WHITE)[i % 6]
    bit.style.width = `${roll.between(12, 30)}px`
    bit.style.height = `${roll.between(10, 22)}px`
    bit.style.transform = `rotate(${roll.between(0, 360)}deg)`
    fall.style.setProperty('--x', `${Math.cos(a) * far}px`)
    fall.style.setProperty('--y', `${Math.sin(a) * far}px`)
    fall.style.setProperty('--turn', `${roll.between(-720, 720)}deg`)
    fall.style.animationDelay = `${roll.between(0, 90)}ms`
    fall.style.animationDuration = `${roll.between(1500, 2400)}ms`
    el.appendChild(fall)
  }
  return el
}
