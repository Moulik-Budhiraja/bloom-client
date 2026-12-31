// Albums, artists, playlists and the queue that follows the listener around the library.
import { app, changed, close, open, top, trouble } from './app.js'
import { TICKS } from './api.js'
import { collectionAction } from './actions.js'
import * as art from './art.js'
import { playOn } from './devices.js'
import { Listener, canListen, isTrack, shuffle, watchAudio } from './listen-player.js'
import { downloadAction } from './offline.js'
import { Input, show } from './pages.js'
import { drop, play } from './player.js'
import { prefs } from './preferences.js'
import * as text from './text.js'
import { stopTheme } from './theme.js'
import { Buttons, button, h, icon, Menu, Page, picture, put, Row } from './ui.js'

export { canListen }

const artist = (item) => (item.Artists || []).join(', ') || item.AlbumArtist || ''
const cover = (item, width) => art.poster(item, width) || (item.AlbumId && item.AlbumPrimaryImageTag ? app.client.image(item.AlbumId, 'Primary', item.AlbumPrimaryImageTag, width) : null)
export function audioCard(item) {
  return { picture: cover(item, 480), title: item.Name, line: artist(item) || text.year(item), progress: item.Type === 'AudioBook' ? text.progress(item) : 0 }
}

export function listen(item, options = {}) {
  if (!item || !app.client) return
  if (!isTrack(item)) return open(new Album(item))
  if (!options.local && app.devices && app.devices.target) return app.devices.send(item, options)
  if (!canListen()) return open(trouble('This TV can’t play audio.', [button('Back', close)]))
  if (app.player) app.player.leave()
  drop(true)
  stopTheme(true)
  const player = new Listener(options.items || [item].concat(options.queue || []), options.at || 0, options.shuffled, options.from, options.offline)
  listening()
  return player
}
export function listening() { if (app.listener && !(top() instanceof NowPlaying)) open(new NowPlaying()) }

export function watchListening(bar) {
  const link = bar.whole.find((x) => x.key === 'listening') || button('Now playing', listening)
  link.key = 'listening'
  return watchAudio(() => {
    if (!!app.listener === bar.list.includes(link)) return
    const selected = bar.list[bar.at]
    const update = (items) => {
      const next = items.filter((x) => x !== link), at = next.findIndex((x) => x.key === 'search')
      if (app.listener) next.splice(at < 0 ? next.length : at, 0, link)
      return next
    }
    bar.whole = update(bar.whole)
    const list = update(bar.list)
    if (list.includes(selected)) bar.at = list.indexOf(selected)
    bar.set(list)
  })
}
export function addToPlaylist(item) { open(new PlaylistPicker(item)) }

const title = (name) => {
  const el = h('h1', '', name)
  el.style.cssText = 'white-space:nowrap;overflow:hidden;text-overflow:ellipsis'
  return el
}
const labels = (...parts) => parts.filter(Boolean).join(' · ')
const favorite = (item) => !!(item.UserData && item.UserData.IsFavorite)
function heart(item, redraw) {
  const save = async () => {
    const { client } = app, wanted = !favorite(item)
    try {
      await client.setFavorite(item.Id, wanted)
      if (client !== app.client) return
      item.UserData = Object.assign({}, item.UserData, { IsFavorite: wanted })
      changed()
      redraw()
    } catch (e) { if (client === app.client) open(trouble(e.message, [button('Back', close)])) }
  }
  return { el: h('div', 'button round' + (favorite(item) ? ' on' : ''), icon('heart')), run: save }
}

// Album and player headers share the same cover and caption.
class MusicPage extends Page {
  constructor() {
    super('music')
    this.scroll.style.paddingTop = '90px'
    this.art = h('div')
    this.heading = title('')
    this.facts = h('p', 'facts quiet')
    this.facts.style.cssText = 'margin:16px 0 0;overflow:hidden;text-overflow:ellipsis'
    const caption = h('div', '', this.heading, this.facts)
    caption.style.cssText = 'flex:1;min-width:0'
    const head = this.scroll.appendChild(h('div', '', this.art, caption))
    head.style.cssText = 'display:flex;align-items:center;margin-bottom:32px'
    this.actions = this.add(new Buttons([], 'big'))
    this.actions.el.style.marginBottom = '40px'
  }
  drawHeader(item, line, offline) {
    this.heading.textContent = item.Name
    this.facts.textContent = line
    const url = offline ? null : cover(item, 480)
    if (this.cover === url) return
    this.cover = url
    if (this.art.firstChild && this.art.firstChild.cancel) this.art.firstChild.cancel()
    if (!url) { put(this.art); return }
    const image = picture(url, 480)
    image.style.cssText = 'width:220px;height:220px;margin-right:42px'
    put(this.art, image)
  }
  closed() { if (this.art.firstChild && this.art.firstChild.cancel) this.art.firstChild.cancel() }
}

class Album extends MusicPage {
  constructor(item) {
    super()
    this.item = item
    this.playlist = item.Type === 'Playlist'
    this.drawHeader(item, 'Loading…')
  }
  shown(first) {
    if (first) this.load()
    else if (this.items) this.controls()
    if (!this.off) this.off = watchAudio(() => {
      if (this.items && this.listener !== app.listener) this.controls()
      this.listener = app.listener
    })
  }
  hidden() { if (this.off) this.off(); this.off = null }
  async load() {
    const { client } = app, { item, playlist } = this, id = item.Id
    if (this.loading) return
    this.loading = true
    const isArtist = item.Type === 'MusicArtist', genre = item.Type === 'MusicGenre'
    const filter = isArtist ? { artistIds: id } : genre ? { genreIds: id } : { parentId: id }
    const songs = playlist ? client.get(`/Playlists/${id}/Items`, { userId: client.user }) : client.items(Object.assign({
      recursive: true, includeItemTypes: 'Audio,AudioBook', sortBy: isArtist || genre ? 'Album,ParentIndexNumber,IndexNumber,SortName' : 'ParentIndexNumber,IndexNumber,SortName',
    }, filter))
    const related = (query) => client.items(Object.assign({ recursive: true, sortBy: 'PremiereDate,ProductionYear,SortName', sortOrder: 'Descending' }, query)).then((r) => r.Items, () => [])
    const albums = isArtist || genre ? related(Object.assign({ includeItemTypes: 'MusicAlbum' }, isArtist ? { albumArtistIds: id } : filter)) : []
    const similar = isArtist ? client.similar(id).catch(() => []) : []
    try {
      const [full, result, other, also] = await Promise.all([client.item(id).catch(() => item), songs, albums, similar])
      if (client !== app.client || !app.pages.includes(this)) return
      this.item = full
      this.items = result.Items || []
      for (const row of this.lines.slice(1)) this.drop(row)
      this.controls()
      const row = (title, items) => { if (items.length) this.add(new Row({ title, items, shape: 'square', draw: audioCard, open: listen })) }
      row('Albums', other)
      if (this.items.length) {
        this.songs = this.add(new Row({
          title: playlist ? 'Playlist' : 'Tracks', items: this.items, shape: this.items.some(isTrack) ? 'square' : 'wide',
          draw: (x) => ({ picture: isTrack(x) ? cover(x, 480) : art.wide(x, 530), title: x.Name, line: labels(artist(x), text.seconds(x) && text.clock(text.seconds(x))) }),
          open: (x) => this.startAt(x), hold: (x) => this.menu(x),
        }))
      }
      row('Similar artists', also.filter((x) => x.Type === 'MusicArtist'))
      this.focusFirst()
    } catch (error) {
      if (client !== app.client || !app.pages.includes(this)) return
      this.facts.textContent = error.message
      this.actions.set([button('Try again', () => this.load())])
      this.focusFirst()
    } finally { this.loading = false }
  }
  controls() {
    const { item, items } = this, time = items.reduce((n, x) => n + text.seconds(x), 0)
    this.drawHeader(item, labels(artist(item), text.year(item), items.length ? `${items.length} ${items.length === 1 ? 'item' : 'items'}` : 'Nothing here yet', time && text.runtime(time)))
    const audio = items.length && items.every(isTrack), add = collectionAction(item)
    this.actions.set([
      items.length && button('Play', () => this.startAt(items[0])),
      items.length > 1 && button('Shuffle', () => this.startAt(items[0], true)),
      items.length && app.devices && button('Play on', () => playOn(items[0], { items })),
      heart(item, () => this.controls()),
      audio && app.listener && button('Play next', () => app.listener.enqueue(items, true)),
      audio && app.listener && button('Add to queue', () => app.listener.enqueue(items)),
      app.listener && button('Now playing', listening),
      add && button(add[0], add[1]),
      ...(item.AlbumArtists || []).map((x) => button(x.Name, () => listen({ ...x, Type: 'MusicArtist' }))),
    ])
  }
  startAt(one, shuffled) {
    const items = this.items.filter((x) => isTrack(x) === isTrack(one)), at = items.indexOf(one)
    if (!isTrack(one)) {
      if (shuffled) shuffle(items)
      play(items[at], { queue: items.slice(at + 1) })
    } else listen(one, { items, at, shuffled, queue: items.slice(at + 1) })
  }
  menu(one) {
    const index = this.items.indexOf(one), edit = this.playlist && one.PlaylistItemId
    open(new Menu(one.Name, artist(one), [
      isTrack(one) && app.listener && ['Play next', () => app.listener && app.listener.enqueue([one], true)],
      isTrack(one) && app.listener && ['Add to queue', () => app.listener && app.listener.enqueue([one])],
      !isTrack(one) && ['Details', () => show(one)],
      ['Add to playlist', () => addToPlaylist(one)],
      downloadAction(one),
      edit && index > 0 && ['Move up', () => this.edit(one, index - 1)],
      edit && index < this.items.length - 1 && ['Move down', () => this.edit(one, index + 1)],
      edit && ['Remove from playlist', () => this.edit(one)],
    ], close))
  }
  async edit(one, to) {
    if (this.busy) return
    this.busy = true
    const path = `/Playlists/${this.item.Id}/Items`, { client } = app
    try {
      if (to == null) await client.send('DELETE', path, { entryIds: one.PlaylistItemId })
      else await client.post(`${path}/${one.PlaylistItemId}/Move/${to}`)
      if (client !== app.client) return
      changed()
      const items = this.items.filter((x) => x !== one)
      if (to != null) items.splice(to, 0, one)
      this.items = items
      this.controls()
      if (!items.length) this.drop(this.songs)
      else { this.songs.set(items); if (to != null) { this.songs.at = to; if (this.line === this.songs) this.songs.focus() } }
    } catch (e) { if (top() === this) open(trouble(e.message, [button('Back', close)])) }
    finally { this.busy = false }
  }
}

class PlaylistPicker extends Page {
  constructor(item) {
    super('search')
    this.scroll.style.paddingTop = '90px'
    this.scroll.appendChild(title('Add to playlist'))
    this.status = this.scroll.appendChild(h('p', 'facts quiet', item.Name))
    this.item = item
    this.type = isTrack(item) ? 'Audio' : 'Video'
    this.create = this.add(new Buttons([button('New playlist', () => this.namePlaylist())], 'big'))
    this.create.el.style.marginBottom = '42px'
  }
  async shown(first) {
    if (!first) return
    try {
      const { Items } = await app.client.items({ recursive: true, includeItemTypes: 'Playlist', sortBy: 'SortName' })
      if (!app.pages.includes(this)) return
      const items = Items.filter((x) => !x.MediaType || x.MediaType === this.type)
      if (items.length) this.add(new Row({ title: 'Playlists', shape: 'square', items, draw: audioCard, open: (x) => this.save(x) }))
    } catch (e) { this.status.textContent = e.message }
  }
  namePlaylist() {
    if (!this.input) {
      this.input = this.add(new Input('Playlist name', () => {}, () => this.save()), this.create)
      this.create.set([button('Create', () => this.save())])
    }
    this.focus(this.input)
  }
  async save(list) {
    if (this.busy) return
    const { client } = app, id = this.item.Id, name = list ? list.Name : this.input.el.value.trim()
    if (!name) { this.status.textContent = 'Enter a name.'; return }
    this.busy = true
    try {
      if (list) await client.post(`/Playlists/${list.Id}/Items`, undefined, { ids: id, userId: client.user })
      else await client.post('/Playlists', { Name: name, MediaType: this.type, UserId: client.user, Ids: [id] })
      if (client === app.client) changed()
      if (top() === this) close()
    } catch (e) { this.status.textContent = e.message; this.busy = false }
  }
}

// Chapter and lyric lines use the same remote navigation. With timed lyrics, let
// the music move the focus until someone wants to read ahead.
class Lines extends Page {
  constructor(player, chapters) {
    super('menu groups')
    this.player = player
    this.entry = player.queue[player.at]
    this.scroll.appendChild(title(chapters ? 'Chapters' : 'Lyrics'))
    this.scroll.appendChild(h('p', 'quiet', player.item.Name))
    const rows = chapters || player.lyrics
    this.timed = !!chapters || rows.some((x) => x.Start > 0)
    rows.forEach((x, i) => {
      const at = (chapters ? x.StartPositionTicks : x.Start) / TICKS || 0
      const label = chapters ? labels(text.clock(at), x.Name || `Chapter ${i + 1}`) : x.Text || '♪'
      const run = () => {
        if (this.timed) { player.seek(at); this.manually = false }
        if (chapters) close()
      }
      this.add(new Buttons([button(h('span', '', label), run)])).time = at
    })
  }
  shown() {
    clearInterval(this.timer)
    this.timer = setInterval(() => this.follow(), 350)
    this.follow()
  }
  hidden() { clearInterval(this.timer) }
  key(key) {
    if (key === 'up' || key === 'down') this.manually = true
    return super.key(key)
  }
  follow() {
    const { player } = this
    if (!player.current || player.queue[player.at] !== this.entry) { if (top() === this) close(); return }
    if (!this.timed || this.manually) return
    let i = this.lines.length - 1
    while (i > 0 && this.lines[i].time > player.now + 0.2) i--
    if (i !== this.at) this.focus(this.lines[i])
  }
}

class NowPlaying extends MusicPage {
  constructor() {
    super()
    this.time = h('span')
    this.end = h('span')
    this.fill = h('i')
    this.fill.style.cssText = 'display:block;height:100%;background:currentColor;border-radius:4px'
    const track = h('div', '', this.fill)
    track.style.cssText = 'flex:1;margin:0 24px;height:8px;border-radius:4px;background:rgba(132,132,132,.45)'
    const seek = button([this.time, track, this.end], () => {
      if (this.isPointed) {
        const box = track.getBoundingClientRect()
        app.listener.seek((this.pointer - box.left) / box.width * app.listener.length)
      } else app.listener.toggle()
    })
    seek.el.addEventListener('mousedown', (event) => { this.pointer = event.clientX })
    seek.el.style.width = '1766px'
    this.timeline = this.add(new Buttons([seek]))
    this.timeline.el.style.marginBottom = '24px'
    this.options = this.add(new Buttons([], 'seasons'))
  }
  shown() {
    if (!app.listener) { close(); return }
    if (!this.off) this.off = watchAudio(() => this.draw())
    clearInterval(this.timer)
    this.timer = setInterval(() => this.tick(), 500)
  }
  hidden() { if (this.off) this.off(); this.off = null; clearInterval(this.timer) }
  key(key) {
    if (this.line === this.timeline && (key === 'left' || key === 'right')) {
      app.listener.key(key === 'left' ? 'rewind' : 'forward')
      this.tick()
      return true
    }
    return super.key(key)
  }
  tick() {
    const p = app.listener
    if (!p) return
    this.time.textContent = p.problem || (p.isOpening ? 'Opening…' : text.clock(p.now))
    this.end.textContent = p.length ? text.clock(p.length) : ''
    this.fill.style.width = (p.length ? Math.min(100, p.now / p.length * 100) : 0) + '%'
  }
  draw() {
    const p = app.listener
    if (!p) { if (top() === this) close(); return }
    const item = p.full, chapters = item.Chapters || [], hasBook = item.Type === 'AudioBook'
    this.drawHeader(item, labels(artist(item), item.Album), p.offline)
    this.tick()
    this.actions.set([
      button(p.isPaused ? 'Play' : 'Pause', () => p.toggle()),
      button(`Back ${prefs.skipBack}s`, () => p.key('rewind')),
      button(`Forward ${prefs.skipForward}s`, () => p.key('forward')),
      !hasBook && button('Previous', () => p.previous()),
      p.after && button('Next', () => p.next()),
      button('Stop', () => p.leave()),
      !p.offline && heart(item, () => this.draw()),
    ])
    this.options.set([
      chapters.length && button('Chapters', () => open(new Lines(p, chapters))),
      p.lyrics.length && button('Lyrics', () => open(new Lines(p))),
      button(`Speed · ${p.rate}×`, () => this.choices('Speed', [0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4], (x) => `${x}×`, (x) => p.speed(x, true), p.rate)),
      button(p.minutes > 0 ? `Sleep · ${p.minutes} min` : p.minutes ? 'Sleep at end' : 'Sleep timer', () => this.choices('Sleep timer', [0, 15, 30, 45, 60, 90, -1], (x) => x < 0 ? 'At the end' : x ? `${x} min` : 'Off', (x) => p.sleep(x), p.minutes || 0)),
      !hasBook && button(p.original ? 'Shuffle on' : 'Shuffle', () => p.shuffle()),
      !hasBook && button(['Repeat', 'Repeat all', 'Repeat one'][p.repeat], () => { p.repeat = (p.repeat + 1) % 3; this.draw() }),
      p.queue.length > p.at + 1 && button('Clear upcoming', () => p.clearUpcoming()),
      !p.offline && app.devices && button('Play on', () => {
        const at = p.at, entry = p.queue[at], from = p.now
        const same = () => p.current && p.queue[p.at] === entry
        playOn(item, {
          items: p.queue.map((x) => x.item), at,
          get from() { return same() ? p.now : from },
          onSent() { if (same()) p.toggle(false) },
        })
      }),
      !p.offline && button('Add to playlist', () => addToPlaylist(item)),
      !p.offline && item.AlbumId && button('Go to album', () => listen({ Id: item.AlbumId, Type: 'MusicAlbum', Name: item.Album })),
      ...(p.offline ? [] : item.ArtistItems || []).map((x) => button(x.Name, () => listen({ ...x, Type: 'MusicArtist' }))),
    ])
    const selected = this.entry !== p.queue[p.at] || this.index !== p.at
    this.entry = p.queue[p.at]
    this.index = p.at
    if (!this.row) {
      this.row = this.add(new Row({
        title: 'Queue', items: [], shape: 'square', draw: ({ item, local }) => local ? { title: item.Name, line: artist(item) } : audioCard(item),
        open: (x) => { const current = app.listener, at = current.queue.findIndex((entry) => entry.Id === x.Id); if (at === current.at) current.toggle(); else current.begin(at) },
        hold: (x) => this.menu(app.listener.queue.find((entry) => entry.Id === x.Id)),
      }))
    }
    if (this.row.items.length !== p.queue.length || p.queue.some((entry, i) => this.row.items[i].Id !== entry.Id || this.row.items[i].item !== entry.item)) {
      this.row.set(p.queue.map(({ Id, item, offline }) => ({ Id, item, local: !!offline })))
    }
    if (selected && this.line !== this.row) { this.row.rewind(); this.row.startAt(p.at); this.row.wasHere = true }
    this.reveal()
  }
  menu(entry) {
    const p = app.listener, item = entry.item, index = p.queue.indexOf(entry), here = p.at === index
    if (entry.offline && here) return p.toggle()
    open(new Menu(item.Name, artist(item), [
      !here && ['Play next', () => p.move(entry, index < p.at ? p.at : p.at + 1)],
      index > 0 && ['Move earlier', () => p.move(entry, index - 1)],
      index < p.queue.length - 1 && ['Move later', () => p.move(entry, index + 1)],
      !here && ['Remove from queue', () => p.remove(entry)],
      !entry.offline && ['Add to playlist', () => addToPlaylist(item)],
      !entry.offline && downloadAction(item),
    ], close))
  }
  choices(name, values, label, save, current) {
    const page = new Page('menu groups')
    page.scroll.appendChild(title(name))
    page.scroll.appendChild(h('p', 'quiet', app.listener.item.Name))
    const owner = app.listener
    for (const value of values) {
      const line = page.add(new Buttons([button(label(value), () => { if (owner.current) save(value); close() })]))
      if (value === current) page.preferred = line
    }
    open(page)
  }
}
