// Lines of text over the video, from the server or straight from the file.
import { app } from './app.js'
import { TICKS } from './api.js'
import { h } from './ui.js'
import { canReadFile, isPGS } from './session.js'
import { Away, FileSubtitles } from './mkv.js'

/** Turns the text of a line, with its bits of HTML and ASS, into something to show. */
export function clean(words) {
  return words
    .replace(/\{[^}]*\\p[1-9][^}]*\}[^{]*/g, '').replace(/\{[^}]*\}/g, '')
    .replace(/\\N/g, '\n').replace(/\\n/g, ' ').replace(/\\h/g, ' ')
    .replace(/<br\s*\/?>/gi, '\n').replace(/\r/g, '')
    .replace(/<(?!\/?i>)[^>]*>/gi, '').trim()
}

const isInFile = (session, stream) => canReadFile(session.source) && !stream.IsExternal

/** Reads what's shown around a moment before the film is played. Only from the film itself: the server would have to go through all of it, for a title that may never be played. */
export function readAhead(session, time) {
  const { subtitle } = session
  if (!subtitle || session.isBurnedIn || !isInFile(session, subtitle)) return null
  const file = new FileSubtitles(session, subtitle)
  file.look(time).then((found) => { if (found) file.near(time) }, () => file.close())
  return file
}

/**
 * Gets hold of a track's lines: from the file itself, or else from the server, which can do it for text. Throws `Away` when it's worth asking again.
 * With `isLong` that's only when nobody answers, because trouble that the server still has after a while won't pass. `turn` has the moment to begin with, and the file while it's being opened.
 */
async function find(session, stream, turn, isLong) {
  if (isInFile(session, stream)) {
    if (!turn.file || !turn.file.isOpen) turn.file = new FileSubtitles(session, stream)
    try { if (await turn.file.open(turn.time)) return { file: turn.file } } catch (e) { turn.file = null; if (e instanceof Away && !(isLong && e.status)) throw e /* The server can still help. */ }
    if (turn.isOver) return null
  }
  if (isPGS(stream)) throw new Error('These can’t be read')
  const answer = await app.client.get(`/Videos/${session.item.Id}/${session.source.Id}/Subtitles/${stream.Index}/0/Stream.js`, null, 600000).catch((e) => { throw e.status && (isLong || e.status < 502) ? e : new Away(e.status) })
  return { lines: answer.TrackEvents.map((x) => ({ start: x.StartPositionTicks / TICKS, end: x.EndPositionTicks / TICKS, words: clean(x.Text) })).filter((x) => x.words).sort((a, b) => a.start - b.start) }
}

export class Subtitles {
  constructor(el, canvas) { this.el = el; this.canvas = canvas; this.delay = 0; this.isSecond = !canvas }

  /** Shows a track, or none. `failed` hears about one that can't be read. `early` is what `readAhead` gave, and `time` where the film is. */
  async use(session, stream, failed, early, time = 0) {
    this.stop()
    if (!stream) return
    if (stream.localLines) { this.lines = stream.localLines; return }
    const mine = this.turn = { file: early, time, isOver: false }
    // A line that's gone says nothing about the track, so it's tried again for as long as the film is on.
    for (let tries = 0; !mine.isOver; tries++) {
      let found = null
      try { found = await find(session, stream, mine, tries > 4) } catch (e) { if (!mine.isOver && !(e instanceof Away)) { failed(); return } }
      if (found && !mine.isOver) { Object.assign(this, found); return }
      if (!mine.isOver) await new Promise((resolve) => setTimeout(resolve, Math.min(8000, 500 * 2 ** tries)))
    }
  }
  stop() {
    if (this.turn) { this.turn.isOver = true; if (this.turn.file) this.turn.file.close() }
    this.turn = null
    this.file = null
    this.lines = null
    this.write([])
    this.draw(null)
  }
  /** Shows what belongs to a moment. */
  at(time) {
    const now = time - this.delay
    if (this.file) {
      this.file.near(now)
      if (this.file.isPictures) return this.draw(this.file.pictureAt(now))
      return this.write(this.file.lines.filter((x) => now >= x.start && now < x.end))
    }
    if (this.lines) this.write(this.lines.filter((x) => now >= x.start && now < x.end))
  }
  write(lines) {
    const words = lines.map((x) => x.words).join('\n')
    if (words === this.words) return
    this.words = words
    this.el.textContent = ''
    // Only slanted text is kept, and everything else is shown as it's written.
    words.split(/(<i>[\s\S]*?<\/i>)/gi).forEach((part) => { const slanted = /^<i>([\s\S]*)<\/i>$/i.exec(part); const plain = (slanted ? slanted[1] : part).replace(/<\/?i>/gi, ''); if (plain) this.el.appendChild(slanted ? h('i', '', plain) : document.createTextNode(plain)) })
  }
  draw(picture) {
    if (picture === this.picture) return
    this.picture = picture
    if (!this.canvas) {
      if (!picture) return
      // A second picture track is rare. Only then does it need a second full-size canvas.
      this.canvas = h('canvas')
      this.canvas.width = 1920
      this.canvas.height = 1080
      this.canvas.style.cssText = 'position:absolute;left:-160px;top:0'
      this.el.parentNode.appendChild(this.canvas)
    }
    const pen = this.canvas.getContext('2d')
    pen.clearRect(0, 0, 1920, 1080)
    if (!picture) return
    const scale = Math.min(1920 / picture.width, 1080 / picture.height), x = (1920 - picture.width * scale) / 2, y = (1080 - picture.height * scale) / 2
    const top = this.isSecond ? Math.min(...picture.parts.map((part) => part.y)) : 0
    for (const part of picture.parts) {
      const small = h('canvas')
      small.width = part.width; small.height = part.height
      small.getContext('2d').putImageData(new ImageData(part.pixels, part.width, part.height), 0, 0)
      pen.drawImage(small, x + part.x * scale, y + (part.y - top) * scale, part.width * scale, part.height * scale)
    }
  }
}

/** A local text track can be SRT, WebVTT or a set of ASS/SSA dialogue events. */
export function subtitleFile(text) {
  const lines = [], content = text.replace(/^\uFEFF/, '').replace(/\r\n?/g, '\n')
  const seconds = (value) => value.replace(',', '.').split(':').reduce((sum, n) => sum * 60 + Number(n), 0)
  const add = (from, to, words) => {
    const start = seconds(from), end = seconds(to)
    words = clean(words)
    if (words && end > start && Number.isFinite(end) && start >= 0) lines.push({ start, end, words })
  }
  if (/^Dialogue:/im.test(content)) {
    for (const row of content.split('\n')) {
      const event = /^Dialogue:\s*[^,]*,([^,]+),([^,]+),(?:[^,]*,){6}(.+)$/i.exec(row)
      if (event) add(event[1], event[2], event[3])
    }
  } else {
    for (const block of content.split(/\n[ \t]*\n/)) {
      const cue = /^([\d:.,]+)[ \t]*-->[ \t]*([\d:.,]+)[^\n]*\n([\s\S]+)$/m.exec(block)
      if (cue) add(cue[1], cue[2], cue[3])
    }
  }
  return lines.sort((a, b) => a.start - b.start)
}
