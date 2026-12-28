// What this account's other devices are playing, and the menu to steer it or go on with it here.
import { app, close, open, top } from './app.js'
import { TICKS } from './api.js'
import { play } from './player.js'
import { sameId } from './remote.js'
import * as text from './text.js'
import { Behind } from './title.js'
import { Buttons, button, h, Page } from './ui.js'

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
    /** Since when the server says that nothing is on. */
    this.missed = 0
  }
  get id() { return this.session.Id }
  get item() { return this.session.NowPlayingItem }
  get name() { return this.session.DeviceName || this.session.Client || 'another device' }
  get canControl() { return this.session.SupportsRemoteControl !== false }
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
    this.place = isAsked || (!isPaused && (told === this.said || (guess >= told - 1 && guess <= told + gap + 1.5))) ? guess : told
    this.since = this.heard = now
    Object.assign(this, { said: told, missed: 0, session, isPaused })
  }
  pause(on, now = Date.now()) { this.place = this.position(now); this.since = now; this.isPaused = on; this.until = now + 8000 }
}

export class Devices {
  constructor(client) {
    this.client = client
    this.list = []
    this.listeners = new Set()
    /** What was just stopped from here. The server can take a moment to say so too. */
    this.stopped = new Map()
    /** Where each of them was, and since when the server has been saying that. */
    this.places = new Map()
  }
  subscribe(listener) { this.listeners.add(listener); return () => this.listeners.delete(listener) }
  changed() { this.listeners.forEach((listener) => listener()) }
  /** The one to show: what's playing rather than what's paused. */
  get first() { return this.list.find((x) => !x.isPaused) || this.list[0] || null }

  /** The server takes minutes to notice that an app is gone. What plays is somewhere else at least every ten seconds. */
  isStill({ Id: id, NowPlayingItem: item, PlayState: state = {} }, now) {
    const place = `${item.Id} ${state.PositionTicks}`, isPlaying = !!item.RunTimeTicks && !state.IsPaused, last = this.places.get(id)
    const since = isPlaying && last && last.place === place ? last.since : now
    this.places.set(id, { place: isPlaying ? place : '', since })
    return now - since >= 45000
  }
  take(sessions, now = Date.now()) {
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
    this.timer = setTimeout(() => this.follow(), app.player ? 5000 : this.isWatched ? 2000 : this.list.length ? 8000 : 45000)
  }
  rest() { this.isOn = false; this.round = null; clearTimeout(this.timer); clearTimeout(this.soon) }
  look() { if (!this.isOn) return; clearTimeout(this.soon); this.soon = setTimeout(() => this.follow(), 400) }
  watch(on) { this.isWatched = on; if (on && this.isOn) this.follow() }

  toggle(device) { const to = !device.isPaused; device.pause(to); this.changed(); this.tell(device, to ? 'Pause' : 'Unpause') }
  stop(device) {
    this.stopped.set(device.id, { item: device.item.Id, until: Date.now() + 6000 })
    this.list = this.list.filter((x) => x !== device)
    this.changed()
    if (device.canControl) this.tell(device, 'Stop')
  }
  tell(device, command) { this.client.steer(device.id, command).then(() => this.look(), () => this.look()) }
}

/** Says in a page's bar what's on elsewhere, for as long as something is. */
export function watchDevices(bar) {
  const { devices } = app, { elsewhere } = bar
  if (!devices || !elsewhere) return () => {}
  const update = () => {
    const { first } = devices, isIn = bar.list.includes(elsewhere), words = first ? `Playing on ${first.name}` : ''
    if (!!first === isIn && (!first || elsewhere.words === words)) return
    if (first) elsewhere.el.firstChild.textContent = elsewhere.words = words
    if (!!first !== isIn) {
      const on = bar.list[bar.at], list = bar.whole.filter((x) => x !== elsewhere || first)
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
    super('menu elsewhere')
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
    const { item } = device, others = list.filter((x) => x !== device), isAudio = item.MediaType === 'Audio'
    const state = [device.id, item.Id, device.isPaused, device.canControl].concat(others.map((x) => x.id + x.item.Id)).join()
    this.drawTime()
    if (state === this.state) return undefined
    this.state = state
    if (this.itemId !== item.Id) {
      this.itemId = item.Id
      this.title.textContent = text.name(item)
      while (this.behind.firstChild) this.behind.firstChild.remove()
      this.behind.appendChild(new Behind(item).el)
    }
    const selected = this.line && this.line.action
    this.at = -1
    while (this.lines.length) this.drop(this.lines[this.lines.length - 1])
    const choice = (label, run, key = label) => { this.add(new Buttons([button(h('span', '', label), run)])).action = key }
    if (!isAudio) choice('Play here', () => this.playHere())
    if (device.canControl) {
      choice(device.isPaused ? 'Play' : 'Pause', () => devices.toggle(device), 'pause')
      choice('Stop', () => devices.stop(device))
    }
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
    const item = await client.item(id).catch(() => null)
    this.isStarting = false
    // It went on to the next one meanwhile, so that's the one to take over.
    if (this.current && this.device === device && device.item.Id !== id) { this.playHere(); return }
    if (!item || app.client !== client || !this.current) { if (this.current) this.status.textContent = 'Couldn’t reach the server.'; return }
    const from = device.position()
    // The menu goes, so that Back after the video leads to the page it was opened from.
    this.hidden()
    devices.stop(device)
    if (this.current) close()
    play(item, { from })
  }
  reveal() { /* All of it is on the screen. */ }
}
export const openElsewhere = () => { if (app.devices.first) open(new Elsewhere()) }
