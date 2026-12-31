// What this account's other devices are playing, and the menu to steer it or go on with it here.
import { app, close, open, top, trouble } from './app.js'
import { TICKS } from './api.js'
import { play } from './player.js'
import { listen } from './listen.js'
import { canListen, isTrack, shuffle } from './listen-player.js'
import { arrive, depart } from './motion.js'
import { prefs } from './preferences.js'
import { sameId } from './remote.js'
import * as text from './text.js'
import { Behind } from './title.js'
import { Buttons, button, h, Page } from './ui.js'

const nameOf = (x) => x.DeviceName || x.Client || 'another device'
const ours = (client, x) => x.Id && sameId(client.user, x.UserId) && !sameId(client.deviceId, x.DeviceId)
const available = (client, x, item) => {
  if (!ours(client, x) || x.SupportsRemoteControl === false) return false
  const types = x.PlayableMediaTypes || []
  return item ? types.includes(isTrack(item) ? 'Audio' : 'Video') : types.includes('Audio') || types.includes('Video')
}

/** One of them. The server hears from it every ten seconds or so, and in between this counts on by itself. */
export class Device {
  constructor(session, now = Date.now()) { this.begin(session, now) }
  begin(session, now) {
    const state = session.PlayState || {}
    this.session = session
    this.isPaused = !!state.IsPaused
    this.said = this.place = (state.PositionTicks || 0) / TICKS
    this.since = this.heard = now
    this.until = 0
    this.seeking = 0
    this.wanted = {}
    /** Since when the server says that nothing is on. */
    this.missed = 0
  }
  get id() { return this.session.Id }
  get item() { return this.session.NowPlayingItem }
  get name() { return nameOf(this.session) }
  get canControl() { return this.session.SupportsRemoteControl !== false }
  get state() { return this.session.PlayState || {} }
  get canSeek() { return this.canControl && this.state.CanSeek && text.seconds(this.item) > 0 }
  takes(name) { return this.canControl && (this.session.SupportedCommands || []).includes(name) }
  tracks(type) { return this.takes(`Set${type}StreamIndex`) ? (this.item.MediaStreams || []).filter((s) => s.Type === type && s.Index != null) : [] }
  value(key) { return this.wanted[key] ? this.wanted[key].value : this.state[key] }
  change(key, value) { this.wanted[key] = { value, until: Date.now() + 8000 } }
  position(now = Date.now()) {
    const at = this.place + (this.isPaused ? 0 : Math.max(0, now - this.since) / 1000), all = text.seconds(this.item)
    return Math.max(0, all ? Math.min(at, all) : at)
  }
  hear(session, now = Date.now()) {
    if (session.NowPlayingItem.Id !== this.item.Id) return this.begin(session, now)
    const state = session.PlayState || {}, told = (state.PositionTicks || 0) / TICKS, guess = this.position(now), gap = (now - this.heard) / 1000
    // What was asked for here holds until the device says the same, or has had the time to.
    const isAsked = now < this.until && !!state.IsPaused !== this.isPaused
    if (!isAsked) this.until = 0
    const isPaused = isAsked ? this.isPaused : !!state.IsPaused
    const seeking = this.seeking && now < this.seeking && Math.abs(told - guess) > 5
    const behind = !isPaused && (told === this.said || (guess >= told - 1 && guess <= told + gap + 1.5))
    this.place = isAsked || seeking || (!this.seeking && behind) ? guess : told
    if (!seeking) this.seeking = 0
    for (const key of Object.keys(this.wanted)) if (now >= this.wanted[key].until || state[key] === this.wanted[key].value) delete this.wanted[key]
    this.since = this.heard = now
    Object.assign(this, { said: told, missed: 0, session, isPaused })
  }
  pause(on, now = Date.now()) { this.place = this.position(now); this.since = now; this.isPaused = on; this.until = now + 8000 }
}

export class Devices {
  constructor(client) {
    this.client = client
    this.list = []
    this.available = []
    this.target = null
    this.listeners = new Set()
    /** What was just stopped from here. The server can take a moment to say so too. */
    this.stopped = new Map()
    /** Where each of them was, and since when the server has been saying that. */
    this.places = new Map()
  }
  subscribe(listener) { this.listeners.add(listener); return () => this.listeners.delete(listener) }
  changed() { this.listeners.forEach((listener) => listener()) }
  /** The one to show: what's playing rather than what's paused. */
  get first() { return (this.target && this.list.find((x) => x.id === this.target.Id)) || this.list.find((x) => !x.isPaused) || this.list[0] || null }

  /** The server takes minutes to notice that an app is gone. What plays is somewhere else at least every ten seconds. */
  isStill({ Id: id, NowPlayingItem: item, PlayState: state = {} }, now) {
    const place = `${item.Id} ${state.PositionTicks}`, isPlaying = !!item.RunTimeTicks && !state.IsPaused, last = this.places.get(id)
    const since = isPlaying && last && last.place === place ? last.since : now
    this.places.set(id, { place: isPlaying ? place : '', since })
    return now - since >= 45000
  }
  take(sessions, now = Date.now()) {
    sessions = sessions.filter((x) => ours(this.client, x))
    this.available = sessions.filter((x) => available(this.client, x))
    this.stopped.forEach((one, id) => { if (now > one.until) this.stopped.delete(id) })
    const isOver = (x) => { const one = this.stopped.get(x.Id); return !!one && one.item === x.NowPlayingItem.Id }
    const on = sessions.filter((x) => x.Id && x.NowPlayingItem && !isOver(x) && !this.isStill(x, now))
    this.list = this.list.filter((device) => {
      const at = on.findIndex((x) => x.Id === device.id)
      // Between two episodes, and while a device opens the same one in another way, nothing is on for a moment.
      if (at < 0) { device.missed = device.missed || now; return now - device.missed < 5000 }
      device.hear(on.splice(at, 1)[0], now)
      return true
    }).concat(on.map((x) => new Device(x, now)))
    this.changed()
  }
  async refresh() {
    try { const all = await this.client.sessions(); if (this.isOn) { this.lostAt = 0; this.take(all) } } catch (e) {
      // A connection that comes right back leaves everything as it was.
      this.lostAt = this.lostAt || Date.now()
      if (this.isOn && Date.now() - this.lostAt > 30000) this.take([])
    }
  }
  /** Asks again and again. The server says when something starts or stops, so with nothing on this is only for what was missed. Nobody sees it while a video is on. */
  async follow() {
    const mine = this.round = {}
    this.isOn = true
    clearTimeout(this.timer)
    if (!app.player) await this.refresh()
    if (mine !== this.round || !this.isOn) return
    this.timer = setTimeout(() => this.follow(), app.player ? 5000 : this.isWatched || Date.now() - this.sentAt < 15000 ? 2000 : this.list.length || this.target ? 8000 : 45000)
  }
  rest() { this.isOn = false; this.round = null; clearTimeout(this.timer); clearTimeout(this.soon) }
  look() { if (!this.isOn) return; clearTimeout(this.soon); this.soon = setTimeout(() => this.follow(), 400) }
  watch(on) { this.isWatched = on; if (on && this.isOn) this.follow() }

  choose(session) { this.target = session; this.changed(); this.look() }
  /** The destination may have signed into a different account since the menu opened. */
  async send(item, { from, queue, items, at, shuffled } = {}, to = this.target) {
    const { client } = this, page = top(), current = () => app.devices === this && page === top() && !document.hidden
    if (!to || !current()) return
    try {
      const sessions = await client.sessions()
      if (!current()) return
      if (!sessions.some((x) => x.Id === to.Id && x.DeviceId === to.DeviceId && available(client, x, item))) throw new Error()
      const ahead = items ? items.slice(at || 0) : [item].concat(queue || [])
      if (shuffled) shuffle(ahead)
      const ids = ahead.slice(0, 100).map((x) => x.Id)
      await client.send('POST', `/Sessions/${encodeURIComponent(to.Id)}/Playing`, {
        playCommand: 'PlayNow', itemIds: ids.join(','), startPositionTicks: Math.round((from == null ? text.place(ahead[0]) : from) * TICKS),
      })
      this.sentAt = Date.now()
      this.look()
      if (current() && !(page instanceof Destinations)) this.confirm(to)
      return true
    } catch (e) {
      if (current()) open(trouble(`Couldn’t play on ${nameOf(to)}.`, [button('Back', close)]))
      return false
    }
  }

  confirm(to) {
    if (this.notice) this.notice.remove()
    const notice = this.notice = h('h2', '', `Sent to ${nameOf(to)}`)
    notice.style.cssText = 'position:absolute;right:90px;top:60px;max-width:1000px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;background:var(--ground);padding:12px 26px;border-radius:40px;pointer-events:none'
    top().el.appendChild(arrive(notice))
    setTimeout(() => depart(notice), 2400)
  }

  seek(device, at) {
    if (!device.canSeek) return
    device.place = Math.min(Math.max(at, 0), Math.max(text.seconds(device.item) - 1, 0))
    device.since = Date.now()
    device.seeking = device.since + 8000
    this.changed()
    this.tell(device, 'Seek', { seekPositionTicks: Math.round(device.place * TICKS) })
  }

  command(device, name, key, value) {
    if (!device.takes(name)) return
    device.change(key, value)
    this.changed()
    const args = name === 'SetVolume' ? { Volume: String(value) } : key === 'IsMuted' ? {} : { Index: String(value) }
    this.tell(device, 'Command', null, { Name: name, Arguments: args })
  }

  toggle(device) { const to = !device.isPaused; device.pause(to); this.changed(); this.tell(device, to ? 'Pause' : 'Unpause') }
  stop(device) {
    this.stopped.set(device.id, { item: device.item.Id, until: Date.now() + 6000 })
    this.list = this.list.filter((x) => x !== device)
    this.changed()
    if (device.canControl) this.tell(device, 'Stop')
  }
  async tell(device, command, query, body) {
    if (app.devices !== this || !ours(this.client, device.session) || !device.canControl) return
    const id = encodeURIComponent(device.id)
    try {
      if (body) await this.client.post(`/Sessions/${id}/Command`, body)
      else if (query) await this.client.send('POST', `/Sessions/${id}/Playing/${command}`, query)
      else await this.client.steer(id, command)
    } catch (e) {
      if (app.devices === this && top() instanceof Elsewhere && top().device === device) open(trouble(`${device.name} didn’t answer.`, [button('Back', close)]))
    }
    this.look()
  }
}

/** With a title, send just that one. From the bar, choose where the next Play goes. */
export const playOn = (item, options) => open(new Destinations(item, options))

class Destinations extends Page {
  constructor(item, options) {
    super('menu groups')
    this.item = item
    this.options = options
    this.devices = app.devices
    this.scroll.appendChild(h('h1', '', 'Play on'))
    this.status = this.scroll.appendChild(h('p', 'quiet'))
  }
  get current() { return app.devices === this.devices && top() === this }
  async shown() {
    const { devices, item } = this, { client } = devices
    const mine = this.job = {}
    this.status.textContent = 'Looking for devices…'
    this.at = -1
    while (this.lines.length) this.drop(this.lines[this.lines.length - 1])
    const sessions = await client.sessions().catch(() => null)
    if (!this.current || this.job !== mine) return
    const list = (sessions || []).filter((x) => available(client, x, item))
    const choice = (label, run) => this.add(new Buttons([button(h('span', '', label), run)]))
    const target = devices.target
    this.status.textContent = !sessions ? 'Couldn’t reach the server.' : !list.length ? 'No other devices available.' : item ? [text.name(item), text.code(item)].filter(Boolean).join(' · ') : app.account.userName
    if (!item || target) choice(target ? 'This TV' : 'This TV ✓', () => this.pick(null))
    for (const session of list) {
      const name = nameOf(session), duplicate = list.some((x) => x !== session && nameOf(x) === name)
      const selected = target && target.Id === session.Id, label = duplicate && session.Client ? `${name} · ${session.Client}` : name
      const line = choice(selected && !item ? `${label} ✓` : label, () => this.pick(session))
      if (selected) this.focus(line)
    }
    choice(sessions ? 'Refresh' : 'Try again', () => this.shown())
    if (!this.line) this.focusFirst()
  }
  async pick(session) {
    if (this.busy || !this.current) return
    if (!this.item || !session) {
      this.devices.choose(session)
      close()
      if (this.item) {
        const start = isTrack(this.item) ? listen : play
        start(this.item, this.options)
      }
      return
    }
    this.busy = true
    this.status.textContent = `Sending to ${nameOf(session)}…`
    const sent = await this.devices.send(this.item, this.options, session)
    this.busy = false
    if (sent && this.options && this.options.onSent) this.options.onSent()
    if (this.current && sent) { close(); this.devices.confirm(session) }
  }
}

/** The same place in the bar chooses where to play, or steers what's on elsewhere. */
export function watchDevices(bar) {
  const { devices } = app, { elsewhere } = bar
  if (!devices || !elsewhere) return () => {}
  const update = () => {
    const { first, target } = devices, isIn = bar.list.includes(elsewhere)
    const words = first ? `Playing on ${first.name}` : target ? `Play on ${nameOf(target)}` : devices.available.length ? 'Play on' : ''
    if (!!words === isIn && (!words || elsewhere.words === words)) return
    if (words) elsewhere.el.firstChild.textContent = elsewhere.words = words
    if (!!words !== isIn) {
      const on = bar.list[bar.at], list = bar.whole.filter((x) => x !== elsewhere || words)
      bar.at = Math.max(0, list.includes(on) ? list.indexOf(on) : bar.at)
      bar.set(list)
    } else if (bar.hasFocus) bar.focus()
  }
  update()
  return devices.subscribe(update)
}

const about = (item) => (item.Type === 'Episode' ? [text.code(item), item.Name] : item.MediaType === 'Audio' ? [(item.Artists || []).join(', ')] : [])

export class Elsewhere extends Page {
  constructor(device = app.devices.first) {
    super('menu groups elsewhere')
    this.devices = app.devices
    this.device = device
    this.behind = h('div', 'art')
    this.el.insertBefore(this.behind, this.scroll)
    this.title = this.scroll.appendChild(h('h1', ''))
    this.status = this.scroll.appendChild(h('p', 'quiet'))
    this.draw()
  }
  get current() { return top() === this }
  shown() {
    if (!this.stop) this.stop = this.devices.subscribe(() => { if (this.current) this.draw() })
    clearInterval(this.clock)
    this.clock = setInterval(() => this.drawTime(), 1000)
    this.devices.watch(true)
    this.draw()
  }
  hidden() { if (this.stop) this.stop(); this.stop = null; clearInterval(this.clock); this.devices.watch(false) }

  draw() {
    const { devices, device } = this, { list } = devices
    if (!list.includes(device)) {
      // With another one still going, that's what there is to see now.
      if (list.length) { this.device = devices.first; return this.draw() }
      if (this.current) close()
      return undefined
    }
    const { item } = device, others = list.filter((x) => x !== device), isAudio = isTrack(item)
    const volume = device.value('VolumeLevel'), muted = !!device.value('IsMuted'), mute = muted ? 'Unmute' : 'Mute'
    const canPick = devices.available.length || devices.target
    const state = JSON.stringify([device.id, item.Id, device.isPaused, device.canControl, device.canSeek, device.session.SupportedCommands,
      item.MediaStreams, device.value('AudioStreamIndex'), device.value('SubtitleStreamIndex'), volume, muted, !!canPick, others.map((x) => x.id + x.item.Id)])
    this.drawTime()
    if (state === this.state) return undefined
    this.state = state
    if (this.itemId !== item.Id) {
      this.itemId = item.Id
      this.title.textContent = text.name(item)
      while (this.behind.firstChild) this.behind.firstChild.remove()
      this.behind.appendChild(new Behind(item).el)
    }
    const selected = this.line && this.line.action, index = this.line && this.line.at
    this.at = -1
    while (this.lines.length) this.drop(this.lines[this.lines.length - 1])
    const row = (key, list) => {
      const line = this.add(new Buttons(list))
      line.action = key
      if (key === selected) line.at = Math.min(index, line.list.length - 1)
    }
    const choice = (label, run, key = label) => row(key, [button(h('span', '', label), run)])
    if (!isAudio || canListen()) choice('Play here', () => this.playHere())
    if (device.canControl) {
      choice(device.isPaused ? 'Play' : 'Pause', () => devices.toggle(device), 'pause')
      choice('Stop', () => devices.stop(device))
      if (device.canSeek) {
        const skip = (by) => devices.seek(device, device.position() + by)
        row('seek', [button(`Back ${prefs.skipBack}s`, () => skip(-prefs.skipBack)), button('Seek', () => open(new Seek(devices, device))), button(`Forward ${prefs.skipForward}s`, () => skip(prefs.skipForward))])
      }
      if (item.Type === 'Episode' || (isAudio && item.Type !== 'AudioBook' && canListen())) {
        row('tracks', [button('Previous', () => devices.tell(device, 'PreviousTrack')), button('Next', () => devices.tell(device, 'NextTrack'))])
      }
      const sound = []
      if (device.takes('SetVolume') && volume != null) {
        const by = (step) => devices.command(device, 'SetVolume', 'VolumeLevel', Math.min(100, Math.max(0, volume + step)))
        sound.push({ el: h('div', 'button', `Volume ${volume}%`), isLabel: true }, button('−5', () => by(-5)), button('+5', () => by(5)))
      }
      if (device.takes(mute) || device.takes('ToggleMute')) sound.push(button(mute, () => devices.command(device, device.takes(mute) ? mute : 'ToggleMute', 'IsMuted', !muted)))
      if (sound.length) row('volume', sound)
      if (!isAudio) for (const type of ['Subtitles', 'Audio']) {
        const audio = type === 'Audio', stream = audio ? 'Audio' : 'Subtitle', tracks = device.tracks(stream)
        if (tracks.length <= (audio ? 1 : 0)) continue
        const key = `${stream}StreamIndex`, selected = device.value(key)
        if (!audio) tracks.unshift({ Index: -1, Title: 'Off' })
        const list = tracks.map((s) => {
          const chosen = s.Index === (selected == null ? -1 : selected)
          const name = text.track(s, audio)
          return button(h('span', '', `${type} · ${name}${chosen ? ' ✓' : ''}`), () => devices.command(device, `Set${key}`, key, s.Index), () => chosen)
        })
        row(type, list)
      }
    }
    if (canPick) choice('Play on', () => playOn())
    for (const one of others) choice(`${text.name(one.item)} on ${one.name}`, () => { this.device = one; this.draw(); this.focus(this.lines[0]) }, one.id)
    if (!this.lines.length) choice('Back', close)
    this.focus(this.lines.find((x) => x.action === selected) || this.lines[0])
    return undefined
  }
  drawTime() {
    const { device } = this, { item } = device, all = text.seconds(item)
    this.status.textContent = about(item).concat(`On ${device.name}`, all ? `${text.clock(device.position())} of ${text.clock(all)}` : '').filter(Boolean).join(' · ')
  }
  /** Goes on with it on this TV from the same place, and stops it over there. */
  async playHere() {
    const { device, devices } = this, { client } = devices, id = device.item.Id
    if (this.isStarting) return
    this.isStarting = true
    const ids = isTrack(device.item) ? (device.session.NowPlayingQueue || []).map((x) => x.Id).filter(Boolean) : []
    const first = Math.max(0, ids.indexOf(id) - 20)
    const items = ids.length ? (await client.byId(ids.slice(first, first + 100)).catch(() => [])).filter(isTrack) : []
    const at = items.findIndex((x) => x.Id === id)
    const item = items[at] || await client.item(id).catch(() => null)
    this.isStarting = false
    // It went on to the next one meanwhile, so that's the one to take over.
    if (this.current && this.device === device && device.item.Id !== id) { this.playHere(); return }
    if (app.client !== client || !this.current || this.device !== device || !devices.list.includes(device)) return
    if (!item) { this.status.textContent = 'Couldn’t reach the server.'; return }
    const from = device.position()
    // The menu goes, so that Back after the video leads to the page it was opened from.
    this.hidden()
    devices.choose(null)
    devices.stop(device)
    if (this.current) close()
    const start = isTrack(item) ? listen : play
    start(item, at < 0 ? { from, local: true } : { from, local: true, items, at })
  }
}

/** Adjust the time with the remote before sending one seek. */
class Seek extends Page {
  constructor(devices, device) {
    super('menu groups')
    const { item } = device, duration = text.seconds(item)
    this.scroll.appendChild(h('h1', '', 'Seek'))
    const status = this.scroll.appendChild(h('p', 'quiet'))
    let at = Math.round(device.position())
    const move = (by) => {
      at = Math.max(0, Math.min(Math.floor(duration) - 1, at + by))
      status.textContent = `${text.clock(at)} of ${text.clock(duration)}`
    }
    move(0)
    const go = () => {
      close()
      if (app.devices === devices && devices.list.includes(device) && device.item.Id === item.Id) devices.seek(device, at)
    }
    this.add(new Buttons([button('Go to this time', go)]))
    for (const by of [1, 60, 600]) {
      const unit = by === 1 ? '1 second' : `${by / 60} minute${by > 60 ? 's' : ''}`
      this.add(new Buttons([button(`− ${unit}`, () => move(-by)), button(`+ ${unit}`, () => move(by))]))
    }
  }
}
export const openElsewhere = () => app.devices.first ? open(new Elsewhere()) : playOn()
