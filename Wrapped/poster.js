// The poster at the end, painted at a size that's worth keeping.
import { dice, INK, RED, WHITE, YELLOW } from './paper.js'
import { hasBackdrop, hasPoster, plural } from './slides.js'

const DISPLAY = '"Londrina Solid", "Instrument Sans", Instrument, sans-serif', PLAIN = '"Instrument Sans", Instrument, sans-serif'
const load = (url) => new Promise((resolve, reject) => { const image = new Image(); image.crossOrigin = 'anonymous'; image.onload = () => resolve(image); image.onerror = reject; image.src = url })

function shape(pen, points, color) { pen.beginPath(); points.forEach(([x, y], i) => (i ? pen.lineTo(x, y) : pen.moveTo(x, y))); pen.closePath(); if (color) { pen.fillStyle = color; pen.fill() } }
/** Draws letters one by one, each a little crooked, as large as they fit. */
function letters(pen, text, x, y, most, high, color, roll) {
  let size = high
  const widthAt = (px) => { pen.font = `900 ${px}px ${DISPLAY}`; return Array.from(text).reduce((sum, letter) => sum + pen.measureText(letter).width, 0) }
  const wide = widthAt(size)
  if (wide > most) size *= most / wide
  widthAt(size)
  pen.fillStyle = color
  pen.textBaseline = 'alphabetic'
  for (const letter of Array.from(text)) {
    const w = pen.measureText(letter).width
    pen.save()
    pen.translate(x + w / 2, y - size * 0.35)
    pen.rotate(roll.between(-0.07, 0.07))
    const scale = roll.between(0.97, 1.05)
    pen.scale(scale, scale)
    pen.fillText(letter, -w / 2, size * 0.35)
    pen.restore()
    x += w
  }
  return size
}
function lines(pen, text, x, y, most, step) {
  let line = ''
  for (const word of text.split(' ')) {
    const longer = line ? `${line} ${word}` : word
    if (line && pen.measureText(longer).width > most) { pen.fillText(line, x, y); y += step; line = word } else line = longer
  }
  pen.fillText(line, x, y)
  return y + step
}

export function printPoster(canvas, data, story) {
  const pen = canvas.getContext('2d'), number = (n) => n.toLocaleString('en-US'), count = (n, word) => (n ? `${number(n)} ${plural(n, word)}` : '')
  const paint = (image) => {
    const roll = dice(data.year), name = (story.host.name || 'My year').toUpperCase()
    pen.fillStyle = RED
    pen.fillRect(0, 0, 1200, 1800)
    letters(pen, name, 84, 452, 1032, 420, WHITE, roll)
    const hole = [[112, 594], [1100, 516], [1138, 1194], [654, 1306], [72, 1222]]
    pen.save()
    shape(pen, hole)
    pen.clip()
    pen.fillStyle = INK
    pen.fillRect(0, 480, 1200, 860)
    if (image) { const scale = Math.max(1090 / image.width, 800 / image.height), w = image.width * scale, h = image.height * scale; pen.drawImage(image, 605 - w / 2, 910 - h / 2, w, h) }
    pen.restore()
    shape(pen, [[694, 1140], [1166, 1100], [1150, 1328], [712, 1350]], YELLOW)
    letters(pen, String(data.year), 746, 1306, 380, 220, INK, roll)
    const cast = (story.cast || []).filter((x) => x.movies.length > 1).slice(0, 3).map((x) => x.name)
    pen.font = `700 52px ${PLAIN}`
    pen.fillStyle = WHITE
    let y = 1452
    if (cast.length) y = lines(pen, `Starring ${cast.length > 1 ? `${cast.slice(0, -1).join(', ')} and ${cast[cast.length - 1]}` : cast[0]}`, 84, y, 1032, 68) + 14
    pen.fillStyle = INK
    lines(pen, [count(data.movies.length, 'movie'), count(data.episodes.length, 'episode'), count(Math.round(data.seconds / 3600), 'hour')].filter(Boolean).join(', '), 84, y, 1032, 68)
  }
  paint(null)
  const item = [data.favorite && data.favorite.item, ...data.movies, ...data.shows.map((x) => x.item)].filter(Boolean).find((x) => hasBackdrop(x) || hasPoster(x))
  if (!item) return (story.printing = Promise.resolve())
  const url = hasBackdrop(item) ? story.host.picture(`/Items/${item.Id}/Images/Backdrop/0`, { tag: item.BackdropImageTags[0], maxWidth: 1600, quality: 90 }) : story.host.picture(`/Items/${item.Id}/Images/Primary`, { tag: item.ImageTags.Primary, maxWidth: 1200, quality: 90 })
  return (story.printing = load(url).then(paint, () => {}))
}
