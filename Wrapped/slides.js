// What the show is made of. Each slide is `{ name, color, ms, draw(s), song }`, and `s` is its stage: `W` by `H` units, `tall` on a phone that's held upright.
import { MONTHS } from './history.js'
import { at, BLUE, clip, COLORS, confetti, cut, cutout, disc, drawing, frame, GREEN, h, INK, PINK, rays, RED, slab, strip, WHITE, YELLOW } from './paper.js'
import { plain } from './scene.js'

export const plural = (n, word) => (n === 1 ? word : `${word}s`)
const number = (n) => n.toLocaleString('en-US')
const label = (text, size, color = INK) => { const el = h('p', 'w-label', text); el.style.fontSize = `${size}px`; el.style.lineHeight = `${Math.round(size * 1.28)}px`; el.style.color = color; return el }
export const hasPoster = (item) => !!(item.ImageTags && item.ImageTags.Primary)
export const hasBackdrop = (item) => !!(item.BackdropImageTags && item.BackdropImageTags.length)
const margin = (s) => (s.tall ? 24 : 64)
/** "A, B and C" */
const listed = (names) => (names.length < 2 ? names.join('') : `${names.slice(0, -1).join(', ')} and ${names[names.length - 1]}`)

/** Counts up to a number, with letters that are cut anew each time. */
function counting(s, to, size, color, w, ms = 1300) {
  const box = h('div', 'w-counting'), roll = s.roll
  let first
  const show = (n, isLast) => { box.textContent = ''; const el = cutout(number(n), first ? parseFloat(first.style.fontSize) : size, roll, { color, step: 0, wild: 1.3, move: isLast ? 'settle' : 'plain' }); box.appendChild(el); return el }
  // The number as it ends up says how large they all are.
  first = show(to, true)
  box.style.height = `${size * 0.98}px`
  s.fit(first, w, Infinity)
  if (s.isStill) return box
  let last = -1
  s.each((ms0) => {
    const part = Math.min(1, Math.max(0, ms0 - 250) / ms), step = Math.floor(part * 14)
    if (step === last) return
    last = step
    show(part >= 1 ? to : Math.round(to * (1 - (1 - part) ** 3)), part >= 1)
    if (part >= 1) s.sound.thud()
    else if (part > 0) s.sound.tone(240 + step * 22, { length: 0.04, volume: 0.03 })
    return part >= 1
  })
  return box
}

// MARK: Beginning

export const cover = (data, story) => ({
  name: 'cover', color: RED, waits: true, silent: true,
  draw(s) {
    const { W, H, tall, roll } = s, { t, l } = s.pad, items = data.movies.concat(data.shows.map((x) => x.item)).filter(hasPoster).slice(0, 5)
    // The lower two end at the black strip, however little a phone leaves of its height.
    const low = Math.min(240, H - 598), places = tall ? [[W / 2 - 215, -t, -7], [W / 2 + 55, -30 - t, 9], [W / 2 - 77, 60 - t / 2, 4], [W / 2 - 195, low, 6], [W / 2 + 37, low - 18, -6]] : [[W - 463, 18, -7], [W - 176, -30, 9], [W - 300, 128, 4], [W - 472, 362, 6], [W - 206, 400, -6]]
    const w = tall ? 150 : 206
    items.forEach((item, i) => s.add(s.poster(item, w), { x: places[i][0], y: places[i][1], w, h: w * 1.5, turn: places[i][2], move: 'drop', delay: 150 + i * 110, boil: true }))
    if (tall) {
      s.add(strip(264, 40, INK, roll), { x: -10 - l, y: H - 398, w: 264, h: 40, move: 'left', delay: 300 })
      s.add(drawing(70, 230, [[[[30, 4], [66, 0], [40, 230], [0, 230]], YELLOW]]), { x: W - 74, y: H - 212, w: 70, h: 230, move: 'up', delay: 420 })
    } else {
      s.add(drawing(100, 420, [[[[24, 0], [98, 0], [52, 418], [0, 414]], INK]]), { x: W - 562, y: -8, w: 100, h: 420, move: 'down', delay: 260 })
      s.add(drawing(440, 84, [[[[0, 28], [424, 0], [420, 58], [0, 84]], INK]]), { x: -8 - l, y: H - 194, w: 440, h: 84, move: 'left', delay: 320 })
      s.add(drawing(110, 220, [[[[42, 0], [106, 4], [56, 220], [0, 220]], YELLOW]]), { x: W - 640, y: H - 202, w: 110, h: 220, move: 'up', delay: 420 })
    }
    const x = tall ? 22 : 64, y = tall ? H - 350 : H * 0.12, name = cutout((story.host.name || 'Your year').toUpperCase(), tall ? 138 : 212, roll, { color: WHITE, delay: 350, step: 90 })
    const room = tall ? W - 40 : W - 640
    s.add(h('div', 'w-low', name), { x, y, w: room, h: tall ? 136 : 214 })
    s.fit(name, room, tall ? 150 : 236)
    const yw = tall ? 236 : 420, yh = tall ? 88 : 146, tag = h('div', '', at(strip(yw, yh, YELLOW, roll), 0, 0), at(cutout(data.year, tall ? 94 : 158, roll, { delay: 900, step: 70 }), tall ? 18 : 36, tall ? 0 : -4, yw))
    s.add(tag, { x, y: tall ? H - 208 : H * 0.12 + 222, w: yw, h: yh, move: 'left', delay: 700 })
    const play = h('button', 'w-play', drawing(20, 22, [[[[1, 0], [20, 11], [1, 22]], INK]]), 'Play')
    const others = story.years.filter((x) => x.year !== data.year).map((x) => { const el = h('button', 'w-link', String(x.year)); el.style.color = WHITE; return { el, run: () => story.pick(x.year) } })
    const line = h('div', 'w-line', play, ...others.map((x) => x.el))
    s.add(line, { x: tall ? 22 : 70, y: H - (tall ? 92 : 102), w: tall ? W - 100 : W - 720, move: 'rise', delay: 1100 })
    s.choose([{ el: play, run: () => story.begin() }, ...others])
  },
})

/** The numbers at the head of a film reel. The songs load meanwhile. */
export const leader = () => ({
  name: 'leader', color: YELLOW, ms: 2550, silent: true, isAside: true,
  draw(s) {
    const { W, H } = s, looks = [[YELLOW, RED, INK], [BLUE, PINK, INK], [GREEN, YELLOW, INK]], size = Math.min(W, H) * (s.tall ? 0.82 : 0.82)
    let shown = -1, quarter = -1
    const back = h('div'), quarters = [[W / 2, -H / 2], [W / 2, H / 2], [-W / 2, H / 2], [-W / 2, -H / 2]].map(([x, y]) => at(h('div'), x, y, W, H))
    s.el.appendChild(at(back, -W, -H, W * 3, H * 3))
    quarters.forEach((el) => s.el.appendChild(el))
    s.el.appendChild(at(strip(W + 400, 20, INK, s.roll, 5), -200, H / 2 - 10))
    s.el.appendChild(at(strip(20, H + 400, INK, s.roll, 5), W / 2 - 10, -200))
    s.el.appendChild(at(drawing(size, size, [[disc(size, 15, s.roll), WHITE]]), (W - size) / 2, (H - size) / 2))
    const digit = at(h('div'), (W - size) / 2, (H - size) / 2, size, size)
    s.el.appendChild(digit)
    s.each((ms) => {
      const n = Math.min(2, Math.floor(ms / 850)), q = Math.floor((ms % 850) / 212)
      if (n !== shown) {
        shown = n
        quarter = -1
        back.style.background = looks[n][0]
        quarters.forEach((el) => { el.style.background = 'transparent' })
        digit.textContent = ''
        const el = cutout(3 - n, size * 0.92, s.roll, { center: true, wild: 1.6 })
        el.style.lineHeight = `${size * 0.98}px`
        digit.appendChild(el)
        s.sound.tone(n === 2 ? 1000 : 760, { length: 0.1, volume: 0.09, type: 'sine' })
      }
      if (q !== quarter) { quarter = q; if (quarters[q]) quarters[q].style.background = looks[n][1] }
    })
  },
})

// MARK: The year in numbers

export const count = (data) => {
  const movies = data.movies.length, episodes = data.episodes.length, first = movies || episodes, word = plural(first, movies ? 'movie' : 'episode')
  const items = data.movies.concat(data.shows.map((x) => x.item)).filter(hasPoster)
  return {
    name: 'count', color: BLUE, ms: 7500,
    draw(s) {
      const { W, H, tall, roll } = s, x = margin(s)
      if (items.length) {
        // Columns of posters that go past, every other one the other way.
        const w = tall ? 104 : 140, gap = tall ? 12 : 16, columns = Math.ceil((tall ? W + 120 : 660) / (w + gap)), rows = Math.min(8, Math.max(tall ? 4 : 5, Math.ceil(items.length / columns))), wall = h('div', 'w-wall'), all = roll.shuffle(items)
        for (let c = 0; c < columns; c++) {
          const column = at(h('div', c % 2 ? 'w-column w-back' : 'w-column'), c * (w + gap), 0, w), some = []
          for (let i = 0; i < rows; i++) some.push(all[(c * rows + i) % all.length])
          for (const item of some.concat(some)) { const el = s.poster(item, w); el.style.marginBottom = `${gap}px`; column.appendChild(el) }
          column.style.animationDuration = `${rows * 7}s`
          wall.appendChild(column)
        }
        wall.style.height = `${tall ? H : H + 240}px`
        s.add(wall, tall ? { x: -50, y: 430, w: W + 100, h: H, turn: -5, move: 'up', delay: 250 } : { x: W - 610, y: -120, w: 700, h: H + 240, turn: 5, move: 'right', delay: 250 })
      }
      const room = tall ? W - 48 : items.length ? W - 700 : W - 128
      s.add(counting(s, first, tall ? 230 : 380, YELLOW, room), { x, y: tall ? 84 : 64, w: room, move: 'pop', delay: 200, beat: 0.05 })
      s.add(cutout(word, tall ? 84 : 132, roll, { color: WHITE, delay: 1500 }), { x, y: tall ? 294 : 418, w: room })
      if (movies && episodes) s.add(label(`and ${number(episodes)} ${plural(episodes, 'episode')}`, tall ? 24 : 36, WHITE), { x: x + 4, y: tall ? 384 : 556, w: room, move: 'rise', delay: 1900 })
    },
  }
}

export const hours = (data) => {
  const all = Math.round(data.seconds / 3600), long = data.longest, times = long ? Math.floor(data.seconds / (long.RunTimeTicks / 1e7)) : 0
  if (all < 2) return null
  return {
    name: 'hours', color: GREEN, ms: 6500,
    draw(s) {
      const { W, H, tall, roll } = s, size = tall ? Math.min(W - 60, H - 430) : 620, x = tall ? (W - size) / 2 : W - 660, y = tall ? H - size - 40 : (H - size) / 2, c = size / 2
      const face = [[disc(size, 14, roll, 0.03), WHITE]]
      for (let i = 0; i < 12; i++) {
        const a = i * Math.PI / 6, cos = Math.cos(a), sin = Math.sin(a), from = c * (i % 3 ? 0.77 : 0.72), to = c * 0.87, w = c * (i % 3 ? 0.02 : 0.042), p = (r, k) => [c + r * cos - k * sin, c + r * sin + k * cos]
        face.push([[p(from, w), p(to, w), p(to, -w), p(from, -w)], INK])
      }
      const hand = (length, w, color, name) => { const el = drawing(size, size, [[[[c - w * 0.6, c + w], [c + w * 0.6, c + w], [c + w * 0.45, c - length], [c - w * 0.5, c - length * 0.97]], color]]); el.setAttribute('class', `w-paper w-hand w-${name}`); return at(el, 0, 0) }
      const clock = h('div', '', at(drawing(size, size, face), 0, 0), hand(c * 0.52, 26, INK, 'short'), hand(c * 0.74, 26, RED, 'long'), at(drawing(size, size, [[disc(48, 7, roll).map(([a, b]) => [a + c - 24, b + c - 24]), YELLOW]]), 0, 0))
      s.add(clock, { x, y, w: size, h: size, move: tall ? 'up' : 'right', delay: 200, beat: 0.03 })
      // The number may lie over the edge of the clock.
      const left = margin(s), room = tall ? W - 48 : x - left + 120, name = long && label(long.Name, tall ? 22 : 34), most = tall ? room : room - 70
      s.add(counting(s, all, tall ? 190 : 350, YELLOW, room, 1700), { x: left, y: tall ? 80 : 74, w: room, move: 'pop', delay: 200 })
      s.add(cutout(plural(all, 'hour'), tall ? 74 : 132, roll, { color: WHITE, delay: 1700 }), { x: left, y: tall ? 252 : 398, w: room })
      if (times > 1) s.add(h('div', 'w-short', label(`That’s ${number(times)} times`, tall ? 22 : 34), name), { x: left + 2, y: tall ? 336 : 536, w: most, move: 'rise', delay: 2300 })
      if (times > 1) s.fitLine(name, most, () => { name.style.maxWidth = `${most}px` }, tall ? 15 : 20)
    },
  }
}

export const months = (data) => {
  const counts = data.months.map((x) => x.length), most = Math.max(...counts), best = counts.indexOf(most), all = counts.reduce((a, b) => a + b, 0)
  if (counts.filter(Boolean).length < 2 || all < 5) return null
  return {
    name: 'months', color: YELLOW, ms: 7500,
    draw(s) {
      const { W, H, tall, roll } = s, left = tall ? 14 : 58, step = (W - left * 2) / 12, w = tall ? step - 4 : Math.min(92, step - 12), base = H - (tall ? 90 : 84), pw = tall ? 0 : w, isLeft = tall || best >= 6
      // The words lie over half of the columns, which have to stay under them.
      const under = Math.max(1, ...counts.filter((_, i) => tall || (isLeft ? i < 6 : i >= 6))), high = base - (tall ? 330 : 90) - pw * 1.5 - 34, low = base - 330 - pw * 1.5 - 34
      const unit = Math.min(tall ? 18 : 20, (tall ? high - 30 : high) / most, tall ? 99 : Math.max(20, low) / under)
      MONTHS.forEach((name, i) => {
        const x = left + step * i + (step - w) / 2, n = counts[i], delay = 500 + i * 110
        s.add(cutout(name[0], tall ? 24 : 34, roll, { center: true, delay: 300 + i * 40 }), { x: x - 10, y: base + 14, w: w + 20 })
        if (!n) return
        const stack = h('div', 'w-stack'), tower = h('div', 'w-tower'), height = Math.max(4, n * unit)
        const item = data.months[i].filter((x) => x.Type === 'Movie' && hasPoster(x)).sort((a, b) => ((b.UserData || {}).PlayCount || 0) - ((a.UserData || {}).PlayCount || 0))[0] || data.months[i].map(showOf).filter(hasPoster)[0]
        stack.style.height = `${height}px`
        const figure = label(number(n), tall ? (n > 99 ? 14 : 17) : 26)
        figure.style.textAlign = 'center'
        tower.appendChild(figure)
        if (item && (!tall || i === best)) { const el = s.poster(item, tall ? w : pw); tower.appendChild(el) }
        tower.appendChild(stack)
        const full = height + (item && (!tall || i === best) ? (tall ? w : pw) * 1.5 : 0) + (tall ? 24 : 34)
        s.add(tower, { x, y: base - full, w, h: full, move: 'grow', delay, beat: i === best ? 0.04 : 0, origin: '50% 100%' })
        s.on(delay + 260, () => s.sound.tone(180 + n / most * 420, { length: 0.07, volume: 0.05 }))
      })
      const title = cutout(MONTHS[best], tall ? 96 : 132, roll, { delay: 1900, step: 60 }), x = isLeft ? margin(s) : W / 2 + 20, room = tall ? W - 48 : W / 2 - 60
      s.add(title, { x, y: tall ? 88 : 90, w: room })
      s.fit(title, room, 140)
      s.add(cutout('was a big one', tall ? 46 : 76, roll, { delay: 2500, step: 30 }), { x, y: tall ? 184 : 222, w: room })
    },
  }
}
/** An episode goes by the poster of its show. */
const showOf = (item) => (item.Type === 'Episode' ? { Id: item.SeriesId, Name: item.SeriesName, Type: 'Series', ImageTags: item.SeriesPrimaryImageTag ? { Primary: item.SeriesPrimaryImageTag } : {} } : item)

export const genres = (data) => {
  const all = data.genres.slice(0, 5)
  if (all.length < 3) return null
  return {
    name: 'genres', color: INK, ms: 6500,
    draw(s) {
      const { W, H, tall, roll } = s, inks = [WHITE, INK, WHITE, INK, INK], paints = [RED, YELLOW, BLUE, PINK, GREEN]
      const head = tall ? 76 : 56, room = H - head, weights = all.map(([, n]) => 0.28 + n / all[0][1]), sum = weights.reduce((a, b) => a + b, 0)
      let y = head
      all.forEach(([name, n], i) => {
        const height = room * weights[i] / sum, sheet = h('div'), size = Math.min(tall ? 92 : 190, height * 0.86), above = i || tall ? 0 : head, slope = above ? 0 : roll.between(-14, 14), side = 40 + Math.max(s.pad.l, s.pad.r), wide = W + side * 2, deep = above + height + 44 + s.pad.b
        sheet.appendChild(at(drawing(wide, deep, [[[[0, above ? 0 : 14 + slope], [wide, above ? 0 : 14 - slope], [wide, deep], [0, deep]], paints[i]]]), -side, -14 - above))
        const text = cutout(name, size, roll, { color: inks[i], delay: 500 + i * 200, step: 25, wild: 0.7 }), amount = label(number(n), Math.max(22, Math.min(62, height * 0.4)), inks[i])
        text.style.lineHeight = '1'
        text.style.whiteSpace = 'nowrap'
        s.fit(text, W - margin(s) * 2 - (tall ? 84 : 150), height * 1.02)
        const line = at(h('div', 'w-middle', text, amount), margin(s), 0, W - margin(s) * 2, height)
        sheet.appendChild(line)
        s.add(sheet, { x: 0, y, w: W, h: height, move: i % 2 ? 'right' : 'left', delay: 200 + i * 150 })
        s.pulse(text, 0.05)
        s.on(250 + i * 150, () => s.sound.swish(0.08))
        y += height
      })
    },
  }
}

// MARK: What they liked

const cutBackdrop = (s, item, x, y, w, height, points) => {
  const el = s.picture(item, hasBackdrop(item) ? 'Backdrop' : 'Primary', w, height)
  clip(el, cut(points, 1, 1))
  // Chrome can leave the outermost line of what it cuts, so there's nothing there.
  Object.assign(el.style, { boxSizing: 'border-box', padding: '2px' })
  s.add(h('div', 'w-zoom', el), { x, y, w, h: height, move: 'pop', delay: 200, beat: 0.025 })
}

export const favorite = (data) => {
  const { item, plays } = data.favorite || {}
  if (!item || plays < 3) return null
  return {
    name: 'favorite', color: RED, ms: 7000, of: item,
    draw(s) {
      const { W, H, tall, roll } = s, x = margin(s), room = tall ? W - 48 : W - 720 - x
      s.add(drawing(260, 260, [[[[60, 30], [260, 0], [260, 260], [0, 260]], YELLOW]]), { x: W - (tall ? 130 : 180), y: H - (tall ? 120 : 200), w: 260, h: 260, move: 'up', delay: 450 })
      if (tall) cutBackdrop(s, item, 0, H * 0.44, W, H * 0.4, [[0.03, 0.08], [0.97, 0], [1, 0.92], [0.12, 1]])
      else cutBackdrop(s, item, W - 720, 60, 690, 590, [[0.05, 0.06], [0.92, 0], [0.96, 0.92], [0.18, 1], [0, 0.6]])
      s.add(label('You kept coming back to', tall ? 24 : Math.min(34, room / 11.8), WHITE), { x: x + 2, y: tall ? 88 : 90, w: room, move: 'rise', delay: 300 })
      const title = cutout(item.Name, tall ? 84 : 124, roll, { color: WHITE, delay: 700, step: 30 })
      s.add(title, { x, y: tall ? 128 : 146, w: room })
      s.fit(title, room, tall ? H * 0.44 - 140 : 370, 34)
      const w = tall ? 230 : 330, th = tall ? 74 : 104, tag = h('div', '', at(strip(w, th, INK, roll), 0, 0), at(h('div', 'w-middle w-center', cutout(`${number(plays)} plays`, (tall ? 270 : 400) / Math.max(4.6, number(plays).length + 2.6), roll, { color: YELLOW, delay: 1900 })), 0, 0, w, th))
      s.add(tag, { x, y: tall ? H - 116 : H - 172, w, h: 104, move: 'left', delay: 1600, beat: 0.06 })
      s.on(1700, () => s.sound.thud())
    },
  }
}

export const star = (data, story) => {
  const one = (story.cast || []).filter((x) => x.image && x.id)[0]
  if (!one || one.movies.length < 2 || one.movies.length < (story.cast[0].movies.length) * 0.5) return null
  const items = one.movies.filter(hasPoster).slice(0, 12)
  return {
    name: 'star', color: GREEN, ms: 7500, of: one.movies[0],
    draw(s) {
      const { W, H, tall, roll } = s, size = tall ? Math.min(336, W - 40) : 520, cx = tall ? W / 2 : W - 360, cy = tall ? 424 : 292, x = margin(s)
      const sun = rays(W, H, cx, cy, tall ? 13 : 17, YELLOW)
      sun.setAttribute('class', 'w-paper w-sun')
      s.add(sun, { x: 0, y: 0, w: W, h: H, move: 'fade', delay: 200 })
      const face = s.portrait(one, size * 0.92), points = disc(size, 14, roll, 0.03)
      clip(face, 'circle(50%)')
      s.add(h('div', '', at(drawing(size, size, [[points, INK]]), 0, 0), at(face, size * 0.04, size * 0.04)), { x: cx - size / 2, y: cy - size / 2, w: size, h: size, move: 'pop', delay: 350, beat: 0.05 })
      const room = tall ? W - 40 : W - 690, name = cutout(one.name, tall ? 80 : 124, roll, { delay: 800, step: 45 })
      // The words below follow the name, which can take one line or three.
      const below = h('div', 'w-in w-rise', label(`was in ${number(one.movies.length)} of your movies`, tall ? 23 : 34))
      below.style.animationDelay = '1500ms'
      below.style.paddingTop = tall ? '4px' : '10px'
      s.add(h('div', '', name, below), { x, y: tall ? 80 : 88, w: room })
      s.fit(name, room, tall ? 150 : 250)
      // As many next to each other as there's room for.
      const inRow = tall ? Math.min(6, Math.max(4, Math.ceil(items.length / 2))) : Math.max(items.length, 7), pw = Math.min(tall ? 84 : 150, (W - x * 2 + 24) / inRow - (tall ? 6 : 10)), step = Math.min(pw * 1.12, (W - x * 2 + 24) / inRow)
      items.forEach((item, i) => s.add(s.poster(item, pw), { x: x - 6 + (i % inRow) * step + (Math.floor(i / inRow) % 2) * step / 2, y: (tall ? 606 + (H - 844) * 0.5 : H - pw * 1.5 + 6) + Math.floor(i / inRow) * (pw * 1.5 + 6) + (i % 2) * 10, w: pw, h: pw * 1.5, turn: roll.between(-4, 4), move: 'up', delay: 1500 + i * 90, boil: true }))
    },
  }
}

export const show = (data) => {
  const [best, ...others] = data.shows
  if (!best || best.episodes.length < 2) return null
  return {
    name: 'show', color: BLUE, ms: 6500, of: best.item,
    draw(s) {
      const { W, H, tall, roll } = s, x = margin(s), room = tall ? W - 48 : W - 720 - x
      if (tall) cutBackdrop(s, best.item, 0, 380, W, 330, [[0.02, 0.1], [0.9, 0], [1, 0.4], [0.94, 0.92], [0.3, 1], [0.06, 0.8]])
      else cutBackdrop(s, best.item, W - 780, 34, 740, 606, [[0.04, 0.06], [0.82, 0], [1, 0.34], [0.94, 0.8], [0.54, 1], [0.15, 0.88]])
      const name = cutout(best.item.Name, tall ? 150 : 290, roll, { color: WHITE, delay: 500, step: 70 })
      s.add(name, { x, y: tall ? 84 : 100, w: room + (tall ? 0 : 60) })
      s.fit(name, room + (tall ? 0 : 60), tall ? 210 : 270, 40)
      s.add(cutout(`${number(best.episodes.length)} ${plural(best.episodes.length, 'episode')}`, tall ? 58 : 88, roll, { color: YELLOW, delay: 1300, step: 25 }), { x, y: tall ? 304 : 396, w: room + 60, beat: 0.04 })
      if (!others.length) return
      const text = label(`Then ${listed(others.slice(0, 2).map((x) => x.item.Name))}`, tall ? 20 : 27), w = tall ? W - 14 : W - 690, tag = h('div', '', at(strip(w + 40 + s.pad.l, tall ? 74 : 84, PINK, roll), -40 - s.pad.l, 0), at(h('div', 'w-middle', text), x, 0, w - x - 24, tall ? 74 : 84))
      s.fit(text, w - x - 24, tall ? 54 : 40, 18)
      s.add(tag, { x: 0, y: H - (tall ? 116 : 154), w, h: 84, move: 'left', delay: 1700 })
    },
  }
}

/** From the oldest to the newest, one after the other onto a pile. */
export const ages = (data) => {
  const all = data.dated.filter(hasPoster), first = all[0], last = all[all.length - 1]
  if (all.length < 5 || last.ProductionYear - first.ProductionYear < 8) return null
  const most = 22, some = all.length <= most ? all : Array.from({ length: most }, (_, i) => all[Math.round(i * (all.length - 1) / (most - 1))])
  return {
    name: 'ages', color: PINK, ms: 8200, isPile: true,
    draw(s) {
      const { W, H, tall, roll } = s, w = tall ? 190 : 300, cx = tall ? W / 2 : W - 380, cy = tall ? H * 0.55 : H / 2, x = margin(s), room = tall ? W - 48 : W - 760, wide = w * (tall ? 1.95 : 2.3), wait = 600, step = 5000 / some.length
      const size = tall ? 150 : 264, year = at(h('div'), x, tall ? 84 : 110, room)
      s.add(drawing(wide, wide, [[disc(wide, 13, roll), YELLOW]]), { x: cx - wide / 2, y: cy - wide / 2, w: wide, h: wide, move: 'pop', delay: 200, beat: 0.05 })
      // Only the last one stays on top for long.
      some.forEach((item, i) => s.add(s.poster(item, w, i < some.length - 1 ? 0.6 : 1), { x: cx - w / 2 + roll.between(-1, 1) * w * 0.32, y: cy - w * 0.75 + roll.between(-1, 1) * w * 0.12, w, h: w * 1.5, turn: roll.between(-13, 13), move: 'stamp', delay: wait + i * step }))
      s.el.appendChild(year)
      let shown = -1
      s.each((ms) => {
        const i = s.isStill ? some.length - 1 : Math.min(some.length - 1, Math.floor((ms - wait) / step))
        if (i < 0 || i === shown) return
        const isNew = shown < 0 || some[i].ProductionYear !== some[shown].ProductionYear
        shown = i
        if (isNew) { year.textContent = ''; year.appendChild(cutout(some[i].ProductionYear, size, roll, { step: 0, move: s.isCalm ? 'plain' : 'settle', wild: 1.2 })) }
        s.sound.tone(200 + i * 18, { length: 0.05, volume: 0.045, type: 'triangle' })
      })
      s.add(cutout(`From ${first.Name}`, tall ? 40 : 62, roll, { delay: 5700, step: 14, wild: 0.6 }), { x, y: tall ? H - 176 : 402, w: tall ? W - 48 : room, fit: tall ? 74 : 134 })
      s.add(cutout(`to ${last.Name}`, tall ? 40 : 62, roll, { delay: 6200, step: 14, wild: 0.6, color: WHITE }), { x, y: tall ? H - 98 : 546, w: tall ? W - 48 : room, fit: tall ? 74 : 134 })
    },
  }
}

// MARK: Questions

function choices(s, { right, wrong, onAnswer, x, y, w, gap, columns }) {
  const all = s.slide.shuffled || (s.slide.shuffled = s.roll.shuffle([right, ...wrong]))
  const buttons = all.map((item, i) => {
    const el = h('button', 'w-choice', s.poster(item, w)), box = s.add(el, { x: x + (i % columns) * (w + gap), y: y + Math.floor(i / columns) * (w * 1.5 + gap) + (i % 2 ? 12 : 0), w, h: w * 1.5, turn: i % 3 ? 2.5 : -3, move: 'drop', delay: 500 + i * 130 })
    el.setAttribute('aria-label', item.Name)
    return { el, box, item, run: () => answer(item) }
  })
  const answer = (item) => {
    if (s.slide.answer) return
    s.slide.answer = item || right
    s.choose([])
    for (const one of buttons) { one.el.disabled = true; one.el.classList.add(one.item === right ? 'w-right' : 'w-wrong') }
    const isRight = item === right, box = buttons.find((one) => one.item === right), spot = [parseFloat(box.box.style.left) + w / 2, parseFloat(box.box.style.top) + w * 0.6]
    if (isRight) { s.sound.right(); s.el.appendChild(confetti(spot[0], spot[1], s.isTV ? 26 : 60, s.roll)) } else s.sound.wrong()
    onAnswer(isRight)
  }
  if (s.slide.answer) for (const one of buttons) { one.el.disabled = true; one.el.classList.add(one.item === right ? 'w-right' : 'w-wrong', 'w-done') } else { s.choose(buttons); s.on(s.slide.ms - 4500, () => answer(null), true) }
}

export const songQuiz = (item, wrong, record) => ({
  name: 'song', color: PINK, ms: 17000, record, hidesSong: true, isQuestion: true,
  draw(s) {
    const { W, H, tall, roll } = s, size = tall ? 230 : 440, columns = tall ? 2 : wrong.length + 1, w = tall ? Math.min(150, (H - 460) / 3.1) : Math.min(180, (W - 480 - 60) / columns - 24), gap = tall ? 14 : 22
    const groove = (r) => ['circle', r], disk = drawing(620, 620, [[disc(620, 15, roll, 0.03), INK]])
    for (const [, r] of [groove(236), groove(190)]) { const ring = document.createElementNS('http://www.w3.org/2000/svg', 'circle'); for (const [key, value] of [['cx', 310], ['cy', 310], ['r', r], ['fill', 'none'], ['stroke', '#3a3a3a'], ['stroke-width', 7]]) ring.setAttribute(key, value); disk.appendChild(ring) }
    const middle = drawing(230, 230, [[disc(230, 11, roll), YELLOW], [disc(34, 7, roll).map(([a, b]) => [a + 98, b + 98]), PINK]])
    disk.setAttribute('class', 'w-paper w-spin')
    middle.setAttribute('class', 'w-paper w-spin')
    const record0 = h('div', '', at(disk, 0, 0), at(middle, 195, 195))
    record0.style.transform = `scale(${size / 620})`
    record0.style.transformOrigin = '0 0'
    s.add(record0, tall ? { x: W / 2 - size / 2, y: H - 128, w: size, h: size, move: 'up', delay: 250, beat: 0.09 } : { x: -20, y: H - 464, w: size, h: size, move: 'left', delay: 250, beat: 0.09 })
    s.add(cutout('Which movie is this from?', tall ? 68 : 92, roll, { delay: 300, step: 28 }), { x: margin(s), y: tall ? 78 : 88, w: tall ? W - 44 : W - 128, fit: tall ? 140 : 110 })
    const reveal = (isStill) => {
      const { song } = record, text = h('div', 'w-middle', h('div', '', cutout(song.name, tall ? 34 : 50, roll, { color: YELLOW, step: 15, delay: isStill ? 0 : 250, wild: 0.6 }), label(`${song.by}, ${item.Name}`, tall ? 18 : 24, WHITE)))
      const ww = tall ? W - 20 : W - 560, hh = tall ? 128 : 138, tag = h('div', '', at(strip(ww, hh, INK, roll), 0, 0), at(text, 26, 0, ww - 52, hh))
      s.add(tag, { x: tall ? 10 : W - ww - 40, y: H - hh - (tall ? 26 : 34), w: ww, h: hh, move: 'up', delay: isStill ? 0 : 120 })
      s.fit(text.firstChild.firstChild, ww - 60, 60, tall ? 18 : 22)
    }
    choices(s, { right: item, wrong, x: tall ? (W - columns * w - gap) / 2 : 470, y: tall ? 240 : 268, w, gap, columns, onAnswer: () => { reveal(); s.finish(4600) } })
    if (s.slide.answer) reveal(true)
  },
})

export const lineQuiz = (scene, wrong) => ({
  name: 'line', color: BLUE, ms: 15000, isQuestion: true, scene,
  draw(s) {
    const { W, H, tall, roll } = s, columns = tall ? 2 : wrong.length + 1, w = tall ? Math.min(150, (H - 400) / 3) : 190, gap = tall ? 14 : 54, x = margin(s)
    s.add(label('Which movie is this line from?', tall ? 22 : 34, WHITE), { x: x + 2, y: tall ? 82 : 86, w: W - x * 2, move: 'rise', delay: 250 })
    s.add(cutout(`“${scene.say}”`, tall ? 78 : 148, roll, { color: YELLOW, delay: 500, step: 30 }), { x, y: tall ? 122 : 134, w: W - x * 2, fit: tall ? 190 : 232, beat: 0.03 })
    choices(s, { right: scene.item, wrong, x: tall ? (W - columns * w - gap) / 2 : x + 6, y: tall ? 338 : H - 330, w, gap, columns, onAnswer: () => s.finish(1500) })
  },
})

// MARK: A scene

/** `say` in two strips, the shorter one first. */
export function halves(say) {
  const words = say.split(/\s+/)
  if (words.length < 3 || say.length < 14) return [say]
  let best = 1
  for (let i = 1; i < words.length; i++) if (Math.abs(words.slice(0, i).join(' ').length - say.length * 0.46) < Math.abs(words.slice(0, best).join(' ').length - say.length * 0.46)) best = i
  return [words.slice(0, best).join(' '), words.slice(best).join(' ')]
}

/** `test` says which scenes go here, and `after` is the question that comes first. */
export const scenery = (test, color, after) => ({
  name: 'scene', color, isScene: true, silent: true, test, after, ms: 60000,
  hole({ W, H, tall }) {
    const { source } = this.scene, video = (source.MediaStreams || []).find((x) => x.Type === 'Video') || {}, shape = Math.max(1.3, Math.min(2.4, (video.Width || 16) / (video.Height || 9)))
    if (tall) { const height = Math.max(330, Math.min(430, W / (shape * 0.52))); return { x: 0, y: Math.max(110, (H - height - 100) / 2), w: W, h: height } }
    const w = Math.min(W - 72, (H - 72) * shape), height = w / shape
    return { x: (W - w) / 2, y: Math.max(34, (H - height) / 2 - (H - height) * 0.24), w, h: height }
  },
  draw(s) {
    const { W, H, tall, roll } = s, { scene } = this, { x, y, w, h: height } = this.hole(s), edge = tall ? 12 : 16, away = () => roll.between(2, edge)
    const hole = [[x + away(), y + away()], [x + w - away(), y + away()], [x + w - away(), y + height - away()], [x + away(), y + height - away()]]
    s.sheet(frame(W, H, hole, color))
    const still = s.picture(scene.item, hasBackdrop(scene.item) ? 'Backdrop' : 'Primary', w, height), shutter = at(h('div', 'w-shutter', still), x, y, w, height)
    clip(shutter, cut(hole.map(([a, b]) => [a - x, b - y]), w, height))
    s.el.insertBefore(shutter, s.el.firstChild)
    this.shutter = shutter
    const name = scene.item.Type === 'Episode' ? scene.item.SeriesName : scene.item.Name, title = label(name, tall ? 19 : 26), tag = h('div', 'w-tag', title)
    s.add(tag, { x: tall ? 14 : x + 26, y: y - (tall ? 22 : 8), w: tall ? W - 28 : 700, move: 'down', delay: 900 })
    // A name that's still too long ends in dots.
    s.fitLine(title, (tall ? W - 28 : 700) - 40, () => Object.assign(title.style, { maxWidth: `${(tall ? W - 28 : 700) - 40}px`, overflow: 'hidden', textOverflow: 'ellipsis' }), 15)
    const parts = scene.say ? halves(scene.say) : [], looks = [[YELLOW, INK], [INK, WHITE]], sizes = tall ? [50, 58] : [70, 88], most = tall ? W - 60 : Math.min(W - 160, 1000)
    let top = tall ? y + height - 34 : Math.min(H - 34 - parts.length * 104, y + height - 96)
    const boxes = parts.map((part, i) => {
      const [paint, ink] = looks[parts.length === 1 ? 1 : i], text = cutout(part, sizes[parts.length === 1 ? 1 : i], roll, { color: ink, step: 28, wild: 0.6 }), box = h('div', 'w-said', text)
      const place = s.add(box, { x: (tall ? 14 : x + 22) + i * 6, y: top, move: 'left', delay: 0 })
      place.classList.add('w-later')
      s.fitLine(text, most, () => {
        const ww = text.offsetWidth + (tall ? 34 : 60), hh = text.offsetHeight + (tall ? 8 : 12)
        box.insertBefore(at(strip(ww, hh, paint, roll, 9), 0, 0), text)
        text.style.position = 'relative'
        text.style.left = `${tall ? 16 : 28}px`
        text.style.top = `${tall ? 4 : 6}px`
        place.style.top = `${top}px`
        top += hh - 6
      })
      return place
    })
    this.speak = (i) => { if (boxes[i] && boxes[i].classList.contains('w-later')) { boxes[i].classList.remove('w-later'); if (!s.isStill) s.sound.thud(0.16) } }
    if (s.isStill && this.spokenParts) for (let i = 0; i < this.spokenParts; i++) this.speak(i)
  },
})

// MARK: The end

export const credits = (data, story) => ({
  name: 'credits', color: INK, ms: 19000,
  draw(s) {
    const { W, H, tall, roll } = s, list = h('div', 'w-credits'), size = tall ? 22 : 31, head = (text, color) => { const el = cutout(text, tall ? 44 : 64, roll, { color, step: 0, move: 'plain' }); el.style.marginTop = `${size * 1.6}px`; el.style.marginBottom = `${size * 0.5}px`; list.appendChild(el) }
    const line = (text) => { const el = label(text, size, WHITE); el.style.lineHeight = `${size * 1.72}px`; list.appendChild(el) }
    const some = (items, most) => { items.slice(0, most).forEach(line); if (items.length > most) line(`and ${number(items.length - most)} more`) }
    const cast = (story.cast || []).filter((x) => x.movies.length > 1)
    if (cast.length) { head('Starring', YELLOW); some(cast.slice(0, 6).map((x) => x.name), 6) }
    if (data.shows.length) { head(plural(data.shows.length, 'Show'), PINK); some(data.shows.map((x) => x.item.Name), 12) }
    if (data.movies.length) { head(plural(data.movies.length, 'Movie'), RED); some(data.dated.concat(data.movies.filter((x) => !data.dated.includes(x))).map((x) => x.Name), 44) }
    if (story.heard.length) { head(plural(story.heard.length, 'Song'), GREEN); some(story.heard.map((x) => `${x.name}, ${x.by}`), 12); line('Song previews from iTunes') }
    head('And you', BLUE)
    line(story.host.name || 'Yourself')
    const x = tall ? 28 : W * 0.485, holder = at(h('div', 'w-roll', list), x, 0, W - x - 20, H + s.pad.b)
    s.el.appendChild(holder)
    s.each((ms) => { const far = list.offsetHeight + 40, part = s.isStill ? 0.4 : Math.min(1, ms / (s.slide.ms - 1400)); const y = H * (tall ? 0.96 : 0.9) - part * (far + H * (tall ? 0.42 : 0.4)); list.style.webkitTransform = list.style.transform = `translate3d(0,${y.toFixed(1)}px,0)` })
    const bits = tall ? [[-20, 96, 200, 34, RED], [W - 70, 76, 34, 170, GREEN], [W - 200, 300, 220, 32, BLUE]] : [[-10, 18, 340, 56, RED], [W * 0.375, -40, 56, 230, GREEN], [W * 0.19, 626, 320, 62, BLUE], [26, 556, 62, 220, YELLOW]]
    bits.forEach(([bx, by, bw, bh, color], i) => s.add(strip(bw, bh, color, roll, 14), { x: bx, y: by, w: bw, h: bh, move: bw > bh ? 'left' : 'up', delay: 200 + i * 120, boil: true }))
    if (tall) holder.classList.add('w-under')
    const items = roll.shuffle(data.movies.concat(data.shows.map((x) => x.item)).filter(hasPoster)).slice(0, 7), w = tall ? 150 : 340, px = tall ? 60 : W * 0.1, py = tall ? 84 : 100
    items.forEach((item, i) => s.add(s.poster(item, w), { x: px + i * 3, y: py, w, h: w * 1.5, turn: roll.between(-6, 6), move: i % 2 ? 'drop' : 'left', delay: 400 + i * 2500 }))
  },
})

export const ending = (data, story) => ({
  name: 'ending', color: YELLOW, waits: true, ms: 1,
  draw(s) {
    const { W, H, tall, roll } = s, w = tall ? Math.min(340, (H - 290) / 1.5) : 440, sheet = h('canvas', 'w-sheet-print')
    sheet.width = 1200
    sheet.height = 1800
    sheet.style.width = `${w}px`
    sheet.style.height = `${w * 1.5}px`
    story.print(sheet)
    s.add(sheet, { x: tall ? (W - w) / 2 : Math.min(W * 0.155, W * 0.56 - w - 60), y: tall ? 78 : (H - w * 1.5) / 2, w, h: w * 1.5, turn: -2, move: 'drop', delay: 250 })
    const buttons = []
    const add = (name, text, run) => { const el = h('button', `w-${name}`, text); el.style.color = name === 'big' ? WHITE : INK; buttons.push({ el, run }); return el }
    const line = h('div', 'w-line', add('link', 'Play again', () => story.again()), ...story.years.filter((x) => x.year !== data.year).slice(0, tall ? 2 : 4).map((x) => add('link', String(x.year), () => story.pick(x.year))))
    const save = story.host.save && add('big', 'Save your poster', () => story.save(sheet))
    if (save) buttons.unshift(buttons.pop())
    if (tall) {
      const y = 78 + w * 1.5 + 34
      if (save) { save.style.width = '100%'; s.add(save, { x: 24, y, w: W - 48, move: 'rise', delay: 700 }) }
      line.style.justifyContent = 'center'
      s.add(line, { x: 24, y: y + (save ? 76 : 0), w: W - 48, move: 'rise', delay: 850 })
    } else {
      s.add(cutout('The end', 128, roll, { delay: 500, step: 70 }), { x: W * 0.56, y: H / 2 - 160, w: W * 0.42 })
      if (save) s.add(save, { x: W * 0.56, y: H / 2 - 14, w: 340, move: 'rise', delay: 900 })
      s.add(line, { x: W * 0.56, y: H / 2 + (save ? 66 : 0), w: W * 0.42, move: 'rise', delay: 1050 })
    }
    s.choose(buttons)
    s.on(300, () => { s.el.appendChild(confetti(W / 2, H * 0.3, s.isTV ? 30 : 70, roll)); s.sound.right() })
  },
})

/** Three others to choose from, none of which the question gives away. */
export function others(right, items, roll, say = '') {
  const said = ` ${plain(say)} `, isTold = (item) => plain(item.Name).split(' ').some((word) => word.length > 3 && said.includes(` ${word} `))
  return roll.shuffle(items.filter((x) => x.Id !== right.Id && x.Name !== right.Name && hasPoster(x) && !isTold(x))).slice(0, 3)
}
export const isGivenAway = (scene) => { const said = ` ${plain(scene.say)} `; return plain(scene.item.Name).split(' ').some((word) => word.length > 3 && said.includes(` ${word} `)) }
export { COLORS, RED, PINK, GREEN, slab }
