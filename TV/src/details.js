// The full description, credits for the release and the streams of each version.
import qrcode from 'qrcode-generator'
import { close, open } from './app.js'
import { Buttons, button, h, Page, put } from './ui.js'
import { show } from './pages.js'
import * as text from './text.js'

const join = (...parts) => parts.filter(Boolean).join(' · ')
const upper = (value) => (value || '').toUpperCase()
const rate = (bits) => bits ? Number((bits / 1e6).toFixed(2)) + ' Mb/s' : ''
const size = (bytes) => bytes ? (bytes >= 1e9 ? Number((bytes / 1e9).toFixed(2)) + ' GB' : Math.ceil(bytes / 1e6) + ' MB') : ''
const codec = (x) => ({ EAC3: 'Dolby Digital Plus', AC3: 'Dolby Digital', TRUEHD: 'Dolby TrueHD' }[upper(x.Codec)] || upper(x.Codec))
function stream(x) {
  if (x.Type !== 'Video') return join(text.track(x, x.Type === 'Audio'), codec(x), rate(x.BitRate))
  const fps = x.RealFrameRate || x.AverageFrameRate
  return join(x.Width && x.Height && x.Width + ' × ' + x.Height, codec(x), x.VideoRangeType || x.VideoRange,
    fps && Number(Number(fps).toFixed(3)) + ' fps', rate(x.BitRate)) || x.DisplayTitle
}

export function webAddress(value) {
  try {
    const url = new URL(value)
    if (/^https?:$/.test(url.protocol) && !url.username && !url.password && url.href.length < 1800) return url
  } catch (e) { /* Bad metadata from a provider. */ }
  return null
}

/** A link can be taken away without making the TV leave the app. */
export function external(label, address) {
  const url = webAddress(address)
  if (!url) return
  const page = new Page('middle link'), code = qrcode(0, 'M')
  code.addData(url.href)
  code.make()
  const canvas = h('canvas'), n = code.getModuleCount(), pen = canvas.getContext('2d')
  canvas.width = canvas.height = (n + 8) * 5
  pen.fillStyle = 'white'
  pen.fillRect(0, 0, canvas.width, canvas.height)
  pen.fillStyle = 'black'
  for (let y = 0; y < n; y++) for (let x = 0; x < n; x++) if (code.isDark(y, x)) pen.fillRect((x + 4) * 5, (y + 4) * 5, 5, 5)
  page.scroll.appendChild(h('div', '', h('h1', '', label), h('p', '', url.hostname), canvas))
  page.add(new Buttons([button('Back', close)]))
  open(page)
}

export function metadata(item) {
  const rows = []
  const line = (label, value, choices) => { if (value || choices && choices.length) rows.push({ label, value, choices }) }
  const terms = (label, type, entries) => {
    const list = (entries || []).filter((x) => x.Name)
    if (list.some((x) => x.Id)) line(label, null, list.map((x) => ({ name: x.Name, run: () => show({ Type: type, Name: x.Name, Id: x.Id }) })))
    else line(label, list.map((x) => x.Name).join(', '))
  }
  if (item.GenreItems && item.GenreItems.length) terms('Genres', 'Genre', item.GenreItems)
  else line('Genres', (item.Genres || []).join(', '))
  terms(item.Seerr && item.Type === 'Series' ? 'Networks' : 'Studios', 'Studio', item.Studios)
  if (item.OriginalTitle !== item.Name) line('Original title', item.OriginalTitle)
  if (item.CommunityRating != null) line('Rating', Number(item.CommunityRating).toFixed(1))
  if (item.CriticRating != null) line('Critics', Math.round(item.CriticRating) + '%')
  line(item.Type === 'Series' ? 'First aired' : 'Released', text.date(item.PremiereDate))
  const sources = item.MediaSources && item.MediaSources.length ? item.MediaSources : [item]
  sources.forEach((source, index) => {
    if (sources.length > 1) line('', text.versionName(source, index))
    for (const type of ['Video', 'Audio', 'Subtitle']) {
      const lines = (source.MediaStreams || []).filter((x) => x.Type === type).map(stream).filter(Boolean)
      line(type === 'Subtitle' ? 'Subtitles' : type, lines.join('\n'))
    }
    line('File', join(upper(source.Container), size(source.Size), rate(source.Bitrate)))
    line('Location', source.Path)
  })
  line('Added', text.date(item.DateCreated))
  line('Tags', (item.Tags || []).join(', '))
  const links = (item.ExternalUrls || []).filter((x) => webAddress(x.Url))
  line('Links', null, links.map((x) => ({ name: x.Name || webAddress(x.Url).hostname, run: () => external(x.Name || item.Name, x.Url) })))
  return rows
}

// Text can span several screens. Move to the next set of links only when it is in view.
class Details extends Page {
  constructor(item) {
    super('metadata')
    this.draw(item)
  }
  update(item) {
    put(this.scroll)
    this.at = -1
    this.lines = []
    this.draw(item)
    this.initial = true
    this.focusFirst()
  }
  draw(item) {
    const rows = metadata(item)
    this.scroll.appendChild(h('h1', '', item.Name))
    if (item.Taglines && item.Taglines[0]) this.scroll.appendChild(h('h2', '', item.Taglines[0]))
    if (item.Overview) this.scroll.appendChild(h('p', 'description', item.Overview))
    if (!rows.length && !item.Overview) this.scroll.appendChild(h('p', 'description', 'No details available.'))
    for (const { label, value, choices } of rows) {
      if (choices) this.add(new Buttons(choices.map((x) => button(x.name, x.run)), 'field', label))
      else this.scroll.appendChild(h('div', label ? 'field' : 'version', label && h('span', 'label', label), h('div', '', value)))
    }
    this.add(new Buttons([button('Back', close)], 'done'))
  }
  shown(fresh) { if (fresh) this.initial = true }
  reveal(immediate) {
    if (this.initial) { this.initial = false; if (this.line.el.offsetTop > 920) { this.line.blur(); this.at = -1 } return }
    if (!this.line || this.isPointed) return
    const pos = this.line.el.offsetTop
    if (pos < this.y + 60 || pos > this.y + 920) this.scrollTo(Math.max(0, Math.min(this.scroll.offsetHeight - 1080, pos - 180)), immediate)
  }
  key(key) {
    if (key !== 'up' && key !== 'down') return super.key(key)
    const down = key === 'down', end = Math.max(0, this.scroll.offsetHeight - 1080)
    const next = this.lines.slice()
    if (!down) next.reverse()
    const candidate = next.find((line) => this.line ? (down ? line.el.offsetTop > this.line.el.offsetTop : line.el.offsetTop < this.line.el.offsetTop) :
      (down ? line.el.offsetTop >= this.y + 60 : line.el.offsetTop <= this.y + 920))
    if (candidate && candidate.el.offsetTop >= this.y + 60 && candidate.el.offsetTop <= this.y + 920) return this.focus(candidate)
    const y = Math.max(0, Math.min(end, this.y + (down ? 800 : -800)))
    if (y === this.y) return true
    if (this.line) this.line.blur()
    this.at = -1
    this.scrollTo(y)
    if (candidate && candidate.el.offsetTop >= y + 60 && candidate.el.offsetTop <= y + 920) this.focus(candidate)
    return true
  }
}

export function showDetails(item) { return open(new Details(item)) }
