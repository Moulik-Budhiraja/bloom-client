// The server chooses the playlist and start time. The TV opens the file paused
// and reports when it really can play, including after a seek.
import { TICKS } from './api.js'
import { Socket } from './socket.js'

export function utc(text) {
  if (!text) return NaN
  const value = text.replace(/(\.\d{3})\d+/, '$1')
  return Date.parse(/Z$|[+-]\d\d:\d\d$/.test(value) ? value : value + 'Z')
}

export class GroupClock {
  constructor() { this.samples = []; this.origin = Date.now() - performance.now() }
  now() { return this.origin + performance.now() }
  observe(time) { if (time && !this.samples.length) this.origin = time - performance.now() }
  measure(sent, back, answer) {
    const received = utc(answer.RequestReceptionTime), replied = utc(answer.ResponseTransmissionTime)
    if (!received || !replied || replied < received || back - sent > 2000) return
    const delay = Math.max(0, back - sent - (replied - received))
    const origin = (received + replied - sent - back) / 2
    this.samples = this.samples.filter((one) => back - one.at < 60000 && Math.abs(one.origin - origin) <= 250 + delay / 2).slice(-7)
    this.samples.push({ delay, origin, at: back })
    const best = this.samples.reduce((a, b) => b.delay <= a.delay ? b : a)
    this.origin = best.origin
    return Math.round(best.delay / 2)
  }
}

const position = (command) => (command.PositionTicks || 0) / TICKS
const sameCommand = (a, b) => ['Command', 'PlaylistItemId', 'PositionTicks', 'When', 'EmittedAt'].every((key) => a[key] === b[key])
const matches = (id, entry) => id && entry && id.replace(/-/g, '') === entry.ItemId.replace(/-/g, '')
const message = (error) => error && error.message || 'The server didn’t answer.'

export class SyncPlay {
  constructor(client, app, open, warn) {
    this.client = client
    this.app = app
    this.open = open
    this.warn = warn
    this.socket = new Socket(client)
    this.socket.onMessage = (data) => this.handle(data)
    this.socket.onConnect = (first) => { if (!first && this.isActive) this.reconnect() }
    this.listeners = new Set()
    this.access = null
    this.reset()
  }

  get isActive() { return !!this.id }
  get entry() { return this.info && this.info.Playlist[this.info.PlayingItemIndex] }
  get canRejoin() { return this.isAway && !!this.entry }
  get player() { const p = this.app.player; return p && p.group === this && !p.isGone ? p : null }
  subscribe(listener) { this.listeners.add(listener); return () => this.listeners.delete(listener) }
  changed() {
    if (this.player) this.player.drawGroup()
    this.listeners.forEach((listener) => listener())
  }

  reset(error = null) {
    this.cancel()
    clearTimeout(this.clockTimer)
    clearInterval(this.beat)
    clearTimeout(this.offerTimer)
    this.cancelReconnect()
    this.clock = new GroupClock()
    this.id = this.groupName = this.info = this.last = this.offering = this.loading = null
    this.entrySince = NaN
    this.participants = []
    this.isWaiting = this.isAway = false
    this.awaitingSnapshot = false
    this.error = error
    if (this.player) this.player.detachGroup()
    if (this.joining) this.joining(new Error(error || 'The group has ended.'))
    this.changed()
  }

  destroy() {
    if (this.isActive) this.send('Leave')
    this.listeners.clear()
    this.reset()
    this.socket.stop()
  }

  async lookUp() {
    this.access = await this.client.syncPlayAccess()
    const groups = this.access === 'None' ? [] : await this.client.syncGroups()
    this.error = null
    return groups
  }
  create(name) { return this.enter('New', { GroupName: name }) }
  join(group) { return this.enter('Join', { GroupId: group.GroupId }) }
  async enter(action, body) {
    if (this.joining || this.isActive) return
    if (this.access === 'None' || (this.access === 'JoinGroups' && action === 'New')) throw new Error('This account can’t do that.')
    if (!await this.socket.start()) throw new Error('Couldn’t connect to SyncPlay.')
    if (this.app.sync !== this || this.joining || this.isActive) return
    this.error = null
    // The POST can succeed even if the server refuses access to the playlist.
    return new Promise((resolve, reject) => {
      const done = (error) => {
        if (this.joining !== done) return
        this.joining = null
        clearTimeout(timer)
        if (error) reject(error); else resolve()
      }
      this.joining = done
      const timer = setTimeout(() => { done(new Error('The group didn’t answer.')); this.send('Leave') }, 15000)
      this.client.syncPlay(action, body).catch(done)
    })
  }
  leave() {
    if (this.isActive) this.send('Leave')
    this.reset()
    this.socket.stop()
  }
  send(action, body) {
    return this.client.syncPlay(action, body).catch((error) => {
      if (this.isActive) { this.error = message(error); this.changed() }
    })
  }
  reconnect() {
    if (this.isAway) return this.leave()
    this.measure()
    const p = this.player
    // A session can survive the socket. A redundant Join would stop the group
    // for everybody, whereas Ready asks only for the TV's current position.
    if (!p || !this.entry || this.isWaiting || this.loading || p.isOpening || p.waitsSince) return this.joinAgain()
    this.returning = 'checking'
    clearTimeout(this.retry)
    const retry = () => { if (this.retry === timer) this.joinAgain() }
    const timer = this.retry = setTimeout(retry, 4000)
    this.client.syncPlay('Ready', this.state(!p.isPaused)).catch(retry)
  }
  joinAgain() {
    if (!this.isActive || this.isAway) return
    clearTimeout(this.retry)
    this.returning = 'joining'
    const failed = () => {
      if (this.retry === timer) this.reset('Couldn’t reconnect to the group.')
    }
    const timer = this.retry = setTimeout(failed, 15000)
    this.client.syncPlay('Join', { GroupId: this.id }).catch(failed)
  }
  cancelReconnect() {
    clearTimeout(this.retry)
    this.retry = null
    this.returning = false
  }
  stepAway() {
    if (!this.isActive || this.isAway) return
    this.cancelReconnect()
    this.isAway = true
    this.loading = null
    this.cancel()
    this.send('SetIgnoreWait', { IgnoreWait: true })
    this.changed()
  }
  async rejoin() {
    if (!this.canRejoin) return
    const mine = this.turn
    await this.client.syncPlay('SetIgnoreWait', { IgnoreWait: false })
    if (mine !== this.turn || !this.canRejoin) return
    // The group may have moved to another title while the server answered.
    const info = this.info, command = this.last
    this.isAway = false
    const start = command && command.PlaylistItemId === this.entry.PlaylistItemId ? this.place(command) : (info.StartPositionTicks || 0) / TICKS
    await this.load(start)
  }
  wake() {
    if (!this.isActive) return
    this.socket.check()
    this.measure()
    this.schedule()
  }

  handle({ type, data }) {
    if (!data || this.app.sync !== this) return
    if (type === 'SyncPlayCommand') return this.obey(data)
    if (type !== 'SyncPlayGroupUpdate') return
    const about = data.Data
    if (this.id && data.GroupId && data.GroupId !== this.id && ['PlayQueue', 'StateUpdate', 'UserJoined', 'UserLeft', 'GroupLeft'].includes(data.Type)) return
    switch (data.Type) {
      case 'GroupJoined':
        if (this.isAway && about && this.id === (about.GroupId || data.GroupId)) {
          this.awaitingSnapshot = true
          this.send('SetIgnoreWait', { IgnoreWait: true })
          return
        }
        if (!about || (!this.joining && !this.returning)) return
        this.awaitingSnapshot = true
        this.id = about.GroupId || data.GroupId
        this.groupName = about.GroupName || 'Group'
        this.participants = about.Participants || []
        this.cancelReconnect()
        this.error = null
        if (this.joining) this.joining()
        this.measure()
        clearInterval(this.beat)
        this.beat = setInterval(() => this.check(), 200)
        break
      case 'GroupDoesNotExist': return this.reset('The group has ended.')
      case 'LibraryAccessDenied': return this.reset('Someone in the group can’t watch this title.')
      case 'GroupLeft': return this.reset()
      case 'NotInGroup':
        if (this.returning === 'checking') this.joinAgain()
        else if (this.isActive && !this.returning && !this.joining) this.reset('You’re no longer in the group.')
        return
      case 'UserJoined': if (about && !this.participants.includes(about)) this.participants.push(about); break
      case 'UserLeft': this.participants = this.participants.filter((name) => name !== about); break
      case 'StateUpdate': this.isWaiting = !!about && about.State === 'Waiting'; break
      case 'PlayQueue': if (about && this.isActive) this.follow(about); break
      default: return
    }
    this.changed()
  }

  async measure(count = 0) {
    clearTimeout(this.clockTimer)
    const clock = this.clock, mine = this.sample = {}, sent = performance.now()
    const answer = await this.client.serverTime().catch(() => null)
    if (clock !== this.clock || mine !== this.sample || !this.isActive) return
    const ping = answer && clock.measure(sent, performance.now(), answer)
    if (ping != null) {
      this.send('Ping', { Ping: ping })
      this.schedule()
    }
    this.clockTimer = setTimeout(() => this.measure(count + 1), count < 3 ? 150 : 15000)
  }

  async offer(item, from, queue) {
    const mine = this.offering = {}
    let list = [item].concat(queue || []), at = 0
    if (!queue && item.Type === 'Episode' && item.SeriesId) {
      const episodes = await this.client.episodes(item.SeriesId).catch(() => [])
      const available = episodes.filter((x) => x.LocationType !== 'Virtual' && (item.ParentIndexNumber === 0 || x.ParentIndexNumber !== 0))
      const index = available.findIndex((x) => x.Id === item.Id)
      if (index >= 0) { list = available; at = index }
    } else if (!queue && item.PartCount > 1) {
      const parts = await this.client.get('/Videos/' + item.Id + '/AdditionalParts', { userId: this.client.user }).catch(() => null)
      if (parts && parts.Items) list = list.concat(parts.Items)
    }
    if (this.offering !== mine) return
    const first = Math.max(0, at - 50)
    try {
      await this.client.syncPlay('SetNewQueue', { PlayingQueue: list.slice(first, at + 251).map((one) => one.Id), PlayingItemPosition: at - first, StartPositionTicks: Math.round(from * TICKS) })
      if (this.offering === mine) this.offerTimer = setTimeout(() => {
        if (this.offering === mine) this.warn('The group couldn’t play this title. Check that everyone has access.')
      }, 10000)
    } catch (error) { if (this.offering === mine) this.warn(message(error)) }
  }

  follow(info) {
    if (!Array.isArray(info.Playlist)) return
    const snapshot = this.awaitingSnapshot
    this.awaitingSnapshot = false
    if (this.info && utc(info.LastUpdate) < utc(this.info.LastUpdate)) return
    const previous = this.entry
    this.info = info
    const fresh = info.Reason === 'NewPlaylist' || !info.Reason
    if (fresh) { this.offering = null; clearTimeout(this.offerTimer) }
    const changesItem = fresh || !previous || !this.entry || previous.PlaylistItemId !== this.entry.PlaylistItemId
      || previous.ItemId !== this.entry.ItemId || ['SetCurrentItem', 'NextItem', 'PreviousItem'].includes(info.Reason)
    if (changesItem) {
      this.entrySince = utc(info.LastUpdate)
      this.last = null
    }
    if (!this.entry) {
      this.loading = this.last = null
      this.cancel()
      if (this.player) this.player.leave()
      return
    }
    if (this.isAway) {
      if (!fresh || snapshot) return
      this.isAway = false
      this.send('SetIgnoreWait', { IgnoreWait: false })
    }
    if (!changesItem) {
      if (this.player) this.player.drawOptions()
      return
    }
    this.load((info.StartPositionTicks || 0) / TICKS)
  }

  async load(start, command = null) {
    this.cancel()
    this.pending = command
    const mine = this.loading = {}, entry = this.entry
    try {
      const item = await this.client.item(entry.ItemId.replace(/-/g, ''))
      if (this.loading !== mine) return
      if (!item || item.MediaType === 'Audio' || ['Audio', 'AudioBook', 'Photo', 'Book'].includes(item.Type)) throw new Error('This TV can only join a video.')
      if (this.player && matches(this.player.item.Id, entry) && this.player.engine?.state !== 'ended') this.player.prepareGroup(start)
      else this.open(item, { group: this, from: start })
      this.loading = null
      if (this.pending) this.schedule()
      else this.readyAt = start
      this.check()
    } catch (error) {
      if (this.loading !== mine) return
      this.stepAway()
      if (this.player) this.player.leave()
      this.warn(message(error))
    }
  }

  cancel() {
    clearTimeout(this.timer)
    this.turn = {}
    this.timer = 0
    this.pending = this.playing = this.buffering = this.readyAt = this.stalled = null
    this.starting = false
    this.adjust(1)
    this.rate = 1
  }
  place(command) {
    const when = utc(command.When)
    return position(command) + (when && command.Command === 'Unpause' ? Math.max(0, this.clock.now() - when) / 1000 : 0)
  }
  obey(command) {
    if (!this.id || (command.GroupId && command.GroupId !== this.id)) return
    if (!['Pause', 'Unpause', 'Seek', 'Stop'].includes(command.Command)) return
    const emitted = utc(command.EmittedAt)
    if (emitted < this.entrySince) return
    if (command.Command !== 'Stop') {
      const id = this.entry && this.entry.PlaylistItemId
      if (!id || (command.PlaylistItemId != null && command.PlaylistItemId !== id)) return
      // Jellyfin can omit the id. Remember which entry was playing when the
      // command arrived so a later rejoin uses the right position.
      if (command.PlaylistItemId == null) command = Object.assign({}, command, { PlaylistItemId: id })
    }
    if (this.last && emitted < utc(this.last.EmittedAt)) return
    if (this.returning === 'checking') this.cancelReconnect()
    if (this.last && sameCommand(this.last, command)) return
    this.last = command
    this.clock.observe(emitted)
    if (this.isAway) return
    this.cancel()
    this.pending = command
    this.schedule()
  }
  schedule() {
    const command = this.pending, p = this.player
    if (!command || document.hidden) return
    clearTimeout(this.timer)
    this.timer = 0
    if (command.Command === 'Stop') {
      this.loading = null
      this.cancel()
      if (p) p.leave()
      return
    }
    if (this.loading || !p || p.isOpening) return
    const when = utc(command.When), delay = when - this.clock.now()
    this.starting = command.Command === 'Unpause'
    if (delay > 1) {
      p.drawState()
      this.timer = setTimeout(() => this.schedule(), Math.min(1000, delay))
      return
    }
    // A stopped decoder cannot seek, even when the command names the same title.
    if (p.engine?.state === 'ended' && (command.Command === 'Seek' || command.Command === 'Unpause')) {
      return this.load(this.place(command), command)
    }
    this.pending = null
    this.starting = false
    const target = this.place(command), error = Math.abs(target - p.now)
    if (command.Command === 'Unpause') {
      if (when) this.playing = { when, position: position(command) }
      if (!p.isLive && error > (p.isPaused ? 0.035 : 0.12)) this.jump(target)
      p.applyPlay(true)
    } else {
      p.applyPlay(false)
      if (!p.isLive && error > (command.Command === 'Seek' ? 0.001 : 0.025)) p.applySeek(target)
      if (command.Command === 'Seek') this.readyAt = target
      p.show('time')
    }
    p.drawState()
    this.check()
  }

  // Only a remote press goes to the server. An incoming command acts locally.
  request(wanted) {
    if (!this.player) return
    if (!wanted) {
      this.cancel()
      this.player.applyPlay(false)
    } else this.starting = true
    this.player.drawState()
    const mine = this.turn
    this.client.syncPlay(wanted ? 'Unpause' : 'Pause').catch((error) => {
      if (mine === this.turn) this.lost(error)
    })
  }
  seek(target) {
    this.cancel()
    this.player.applyPlay(false)
    this.player.applySeek(target)
    const mine = this.turn
    this.client.syncPlay('Seek', { PositionTicks: Math.round(target * TICKS) }).catch((error) => {
      if (mine === this.turn) this.lost(error)
    })
  }
  move(forward) {
    if (!this.entry) return
    this.send(forward ? 'NextItem' : 'PreviousItem', { PlaylistItemId: this.entry.PlaylistItemId })
  }
  lost(error) {
    this.leave()
    this.error = message(error)
    this.changed()
  }
  state(playing) {
    return { When: new Date(this.clock.now()).toISOString(), PositionTicks: Math.round(this.player.now * TICKS), IsPlaying: playing, PlaylistItemId: this.entry.PlaylistItemId }
  }
  report(playing) {
    const mine = this.turn, report = this.state(playing)
    if (playing) this.playing = { when: utc(report.When), position: position(report) }
    this.client.syncPlay('Ready', report).catch((error) => { if (mine === this.turn) this.lost(error) })
  }
  check() {
    const p = this.player
    if (!p || !this.entry || this.isAway || this.loading || this.returning || document.hidden) return
    if (this.pending && !this.timer) return this.schedule()
    const busy = p.isOpening || !p.engine || p.engine.isSeeking || p.engine.buffering || p.waitsSince
    if (this.readyAt != null) {
      if (busy) return
      if (!p.isLive && Math.abs(p.now - this.readyAt) > 0.3) {
        if (this.tried === this.turn) return p.giveUp('The TV couldn’t reach the group’s position.')
        this.tried = this.turn
        return p.applySeek(this.readyAt)
      }
      this.readyAt = null
      return this.report(false)
    }
    if (!this.playing) return
    if (busy) {
      this.adjust(1)
      if (this.stalled == null) this.stalled = performance.now()
      if (!this.buffering && performance.now() - this.stalled > 500) this.buffering = this.send('Buffering', this.state(!p.isPaused))
      return
    }
    this.stalled = null
    if (this.buffering) {
      const mine = this.turn
      this.playing = null
      this.buffering.then(() => { if (mine === this.turn && this.player) this.report(!p.isPaused) })
      this.buffering = null
      return
    }
    if (!p.isPaused && !p.isLive && p.engine.state === 'playing') this.align(p)
  }
  jump(target) {
    this.adjust(1)
    this.jumped = performance.now()
    this.player.applySeek(target)
  }
  adjust(rate) {
    if (rate === this.rate) return true
    if (!this.player || !this.player.engine || !this.player.engine.adjustRate(rate)) return false
    this.rate = rate
    return true
  }
  align(p) {
    const target = this.playing.position + (this.clock.now() - this.playing.when) / 1000
    const error = target - p.now, distance = Math.abs(error)
    if (distance < (this.rate && this.rate !== 1 ? 0.015 : 0.035)) return this.adjust(1)
    // AVPlay has only whole-number trick speeds. A seek flushes its buffer,
    // so allow the decoder to settle before considering another one.
    if (distance <= 0.18 && this.adjust(1 + Math.sign(error) * (distance > 0.08 ? 0.05 : 0.025))) return
    if (distance < 0.12 || (this.jumped != null && performance.now() - this.jumped < 3000)) return
    if (target >= 0 && (!p.length || target < p.length)) this.jump(target)
  }
}
