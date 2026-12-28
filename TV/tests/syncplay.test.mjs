import test from 'node:test'
import assert from 'node:assert/strict'
import { wait } from './setup.mjs'
import { GroupClock, SyncPlay, utc } from '../src/syncplay.js'
import { Player } from '../src/player.js'
import { prefs } from '../src/preferences.js'
import { TICKS } from '../src/api.js'
import { app as tv, start, top } from '../src/app.js'
import { Page } from '../src/ui.js'

const base = Date.parse('2026-01-01T00:00:00Z')
const date = (ms) => new Date(base + ms).toISOString()
const times = (a, b) => ({ RequestReceptionTime: date(a), ResponseTransmissionTime: date(b) })
const list = (at = 0) => ({
  Reason: 'NewPlaylist', LastUpdate: date(at), StartPositionTicks: 3 * TICKS, PlayingItemIndex: at,
  Playlist: [{ ItemId: 'a', PlaylistItemId: 'one' }, { ItemId: 'b', PlaylistItemId: 'two' }],
})
const command = (Command, seconds, sent, delay = 0) => ({
  GroupId: 'room', PlaylistItemId: 'one', Command, When: date(sent + delay), EmittedAt: date(sent), PositionTicks: seconds * TICKS,
})

test('the TV measures Jellyfin time, discarding slow responses and old samples after sleep', () => {
  assert.equal(utc('2026-01-01T00:00:00.0234567'), base + 23)
  const clock = new GroupClock()
  assert.equal(clock.measure(0, 120, times(10, 110)), 10)
  assert.equal(clock.measure(1000, 1300, times(1240, 1240)), 10)
  assert.equal(clock.origin, base)
  assert.equal(clock.measure(2000, 5000, times(2500, 2510)), undefined)
  assert.equal(clock.measure(5000, 5030, times(5030, 5020)), undefined)
  assert.equal(clock.measure(6000, 6080, times(9000, 9000)), 40)
  assert.equal(clock.origin, base + 2960)
})

function setup(t) {
  const calls = [], played = [], seeks = [], rates = [], warnings = []
  const client = {
    async syncPlay(action, body) { calls.push([action, body]) },
    async item(Id) { return { Id, Type: 'Movie' } },
    async syncGroups() { return [] },
    async syncPlayAccess() { return 'CreateAndJoinGroups' },
    async serverTime() { return null },
  }
  const app = {}
  let now = base
  const group = app.sync = new SyncPlay(client, app, (item, { group, from }) => {
    app.player = {
      item, group, now: from, length: 120, isPaused: true, isOpening: true,
      engine: { state: 'ready', adjustRate(rate) { rates.push(rate); return true } },
      drawGroup() {}, drawState() {}, drawOptions() {}, show() {},
      applyPlay(on) { this.isPaused = !on; this.engine.state = on ? 'playing' : 'paused'; played.push(on) },
      applySeek(to) { this.now = to; seeks.push(to) },
      next: Player.prototype.next, previous: Player.prototype.previous,
      detachGroup() { this.group = null },
      leave() { group.stepAway(); app.player = null },
    }
  }, (text) => warnings.push(text))
  group.id = 'room'
  group.clock.now = () => now
  t.after(() => group.destroy())
  const advance = (ms) => { now = base + ms }
  const update = (Type, Data, GroupId = 'room') => group.handle({ type: 'SyncPlayGroupUpdate', data: { GroupId, Type, Data } })
  const load = async () => {
    update('PlayQueue', list())
    await wait(1)
    app.player.isOpening = false
    group.check()
    return app.player
  }
  return { app, group, client, calls, played, seeks, rates, warnings, advance, update, load }
}

test('a command during opening waits for the correct frame and the measured start time', async (t) => {
  const { app, group, played, seeks, update, calls, advance } = setup(t)
  update('PlayQueue', list())
  group.obey(command('Unpause', 3, 0, 500))
  await wait(1)
  assert.equal(played.length, 0)
  app.player.isOpening = false
  group.check()
  assert.equal(group.starting, true)
  assert.deepEqual(played, [])
  advance(800)
  group.schedule()
  assert.deepEqual(seeks, [3.3])
  assert.deepEqual(played, [true])
  group.obey(command('Unpause', 3, 0, 500))
  group.obey({ ...command('Pause', 9, 900), GroupId: 'other' })
  group.obey({ ...command('Pause', 9, 900), PlaylistItemId: 'two' })
  group.obey(command('Pause', 0, -100))
  assert.deepEqual(played, [true])
  assert.deepEqual(calls, [])
})

test('the TV reports ready once after the seek settles, without echoing the command', async (t) => {
  const { group, calls, advance, seeks, load } = setup(t)
  const p = await load()
  assert.equal(calls[0][1].PositionTicks, 3 * TICKS)
  p.engine.isSeeking = true
  advance(100)
  group.obey(command('Seek', 20, 100))
  group.check()
  assert.deepEqual(seeks, [20])
  assert.equal(calls.length, 1)
  p.engine.isSeeking = false
  group.check()
  group.check()
  assert.deepEqual(calls.map(([name]) => name), ['Ready', 'Ready'])
  assert.deepEqual(calls[1][1], { PositionTicks: 20 * TICKS, PlaylistItemId: 'one', When: date(100), IsPlaying: false })
})

test('an untagged command needs a known entry and counts once even when repeated with its id', async (t) => {
  const { group, calls, load, played, seeks, advance } = setup(t)
  const seek = command('Seek', 19, 100)
  delete seek.PlaylistItemId
  group.obey(seek)
  assert.equal(group.last, null)
  await load()
  advance(100)
  group.obey(seek)
  group.obey(seek)
  group.obey(command('Seek', 19, 100))
  group.obey({ ...command('Pause', 8, 50), PlaylistItemId: null })
  assert.equal(seek.PlaylistItemId, undefined)
  assert.deepEqual(played, [false])
  assert.deepEqual(seeks, [19])
  assert.deepEqual(calls.map(([, body]) => body.PlaylistItemId), ['one', 'one'])
  group.obey({ Command: 'Stop' })
  assert.equal(group.player, null)
})

test('rejoining uses an untagged start received while the TV was away', async (t) => {
  const { group, load, advance } = setup(t)
  const p = await load()
  p.leave()
  const start = command('Unpause', 11, 200)
  delete start.PlaylistItemId
  group.obey(start)
  advance(700)
  await group.rejoin()
  assert.equal(group.player.now, 11.5)
})

test('a replacement cancels a pending untagged start and rejects late commands from the previous entry', async (t) => {
  const { group, load, update, played, advance } = setup(t)
  await load()
  const start = command('Unpause', 15, 100, 500)
  delete start.PlaylistItemId
  group.obey(start)
  assert.equal(group.pending.PlaylistItemId, 'one')
  update('PlayQueue', { ...list(1), LastUpdate: date(200) })
  group.obey(start)
  group.obey(command('Seek', 60, 300))
  await wait(1)
  advance(700)
  group.player.isOpening = false
  group.check()
  assert.equal(group.player.item.Id, 'b')
  assert.equal(group.player.now, 3)
  assert.deepEqual(played, [])
  group.obey({ ...command('Pause', 25, 700), PlaylistItemId: null })
  assert.equal(group.last.PlaylistItemId, 'two')
  assert.equal(group.player.now, 25)
})

test('a delayed Stop cannot cancel a replacement, but a current Stop with a zero id still works', async (t) => {
  const { group, load, update, advance } = setup(t)
  await load()
  advance(300)
  update('PlayQueue', { ...list(1), LastUpdate: date(200) })
  group.obey({ Command: 'Stop', EmittedAt: date(199) })
  await wait(1)
  assert.equal(group.player.item.Id, 'b')
  group.obey({ Command: 'Stop', EmittedAt: date(300), PlaylistItemId: '00000000-0000-0000-0000-000000000000' })
  assert.equal(group.player, null)
})

test('a late command cannot steer a replacement that reuses the entry id', async (t) => {
  const { group, load, update, advance } = setup(t)
  await load()
  advance(500)
  update('PlayQueue', { ...list(), LastUpdate: date(200), Playlist: [{ ItemId: 'b', PlaylistItemId: 'one' }] })
  await wait(1)
  group.player.isOpening = false
  group.check()
  group.obey(command('Pause', 17, 100))
  assert.equal(group.player.item.Id, 'b')
  assert.equal(group.player.now, 3)
  group.obey(command('Pause', 11, 400))
  assert.equal(group.player.now, 11)
})

test('a finish during lookup cannot advance past the next episode', async (t) => {
  const { group, load, update, calls } = setup(t)
  const first = await load()
  update('PlayQueue', { ...list(1), Reason: 'NextItem' })
  Player.prototype.ended.call(first)
  await wait(1)
  assert.equal(group.player.item.Id, 'b')
  assert.deepEqual(calls.filter(([action]) => action === 'NextItem'), [])
  group.player.isOpening = false
  Player.prototype.ended.call(group.player)
  assert.deepEqual(calls.at(-1), ['NextItem', { PlaylistItemId: 'two' }])
})

test('repeating a finished title opens a fresh player', async (t) => {
  const { group, load, update } = setup(t)
  const first = await load()
  first.engine.state = 'ended'
  first.prepareGroup = () => assert.fail('The finished engine cannot seek')
  update('PlayQueue', { ...list(), Reason: 'NextItem', StartPositionTicks: 0 })
  await wait(1)
  assert.notEqual(group.player, first)
  assert.equal(group.player.item.Id, 'a')
  assert.equal(group.player.now, 0)
})

for (const action of ['Seek', 'Unpause']) test(`a direct ${action} reopens a finished video before it can play or report ready`, async (t) => {
  const { group, load, calls, played } = setup(t)
  const first = await load()
  first.engine.state = 'ended'
  first.now = first.length
  group.obey(command(action, 5, 0))
  await wait(1)
  assert.notEqual(group.player, first)
  assert.equal(group.player.now, 5)
  assert.deepEqual(played, [])
  assert.equal(calls.length, 1)
  group.player.isOpening = false
  group.check()
  if (action === 'Seek') {
    assert.equal(calls.length, 2)
    assert.equal(calls[1][0], 'Ready')
    assert.equal(calls[1][1].PositionTicks, 5 * TICKS)
  } else {
    assert.deepEqual(played, [true])
    assert.equal(calls.length, 1)
  }
})

test('automatic intro skipping becomes a manual choice while watching together', async (t) => {
  const { load } = setup(t)
  const player = await load(), previous = prefs['segmentActions.Intro']
  t.after(() => { prefs['segmentActions.Intro'] = previous })
  prefs['segmentActions.Intro'] = 'skip'
  const intro = { type: 'Intro', start: 0, end: 15 }, seeks = []
  Object.assign(player, { segments: [intro], passed: [], pass: Player.prototype.pass, showPrompt(kind) { this.asked = kind }, seek(time) { seeks.push(time) } })
  for (const paused of [true, false]) {
    player.isPaused = paused
    Player.prototype.ask.call(player, 5)
    assert.equal(player.asked, intro)
    assert.deepEqual(seeks, [])
  }
  player.detachGroup()
  Player.prototype.ask.call(player, 5)
  assert.deepEqual(seeks, [15])
})

test('the remote can cancel a scheduled start and change movies without local episodes', async (t) => {
  const { group, calls, load } = setup(t)
  const p = await load()
  group.obey(command('Unpause', 3, 0, 300))
  group.request(false)
  assert.equal(group.starting, false)
  assert.equal(group.pending, null)
  Player.prototype.key.call(p, 'next')
  Player.prototype.key.call(p, 'previous')
  assert.deepEqual(calls.slice(1), [['Pause', undefined], ['NextItem', { PlaylistItemId: 'one' }], ['PreviousItem', { PlaylistItemId: 'one' }]])
  group.seek(12)
  assert.equal(p.now, 12)
  assert.equal(calls.at(-1)[1].PositionTicks, 12 * TICKS)
})

test('a late item lookup cannot reopen a movie after changing the queue or stepping away', async (t) => {
  const { client, group, app, update, calls } = setup(t)
  let finish
  client.item = (Id) => Id === 'a' ? new Promise((resolve) => { finish = resolve }) : Promise.resolve({ Id })
  update('PlayQueue', list())
  update('PlayQueue', list(1))
  update('PlayQueue', list())
  await wait(1)
  finish({ Id: 'a' })
  await wait(1)
  assert.equal(app.player.item.Id, 'b')
  update('PlayQueue', { ...list(), LastUpdate: date(2) })
  group.stepAway()
  finish({ Id: 'a' })
  await wait(1)
  assert.equal(app.player.item.Id, 'b')
  assert.equal(group.canRejoin, true)
  assert.deepEqual(calls, [['SetIgnoreWait', { IgnoreWait: true }]])
})

test('small clock errors change speed temporarily, large errors seek once even on AVPlay', async (t) => {
  const { group, advance, rates, seeks, load } = setup(t)
  const p = await load()
  group.obey(command('Unpause', 3, 0))
  advance(70)
  group.check()
  assert.equal(rates.at(-1), 1.025)
  p.now = 3.065
  group.check()
  assert.equal(rates.at(-1), 1)
  p.engine.adjustRate = () => false
  advance(400)
  group.check()
  advance(900)
  group.check()
  assert.deepEqual(seeks, [3.4])
})

test('buffering is sent before Ready even when the network lags behind the decoder', async (t) => {
  const { group, client, calls, load } = setup(t)
  const p = await load()
  group.obey(command('Unpause', 3, 0))
  let finish
  client.syncPlay = async (action) => {
    calls.push([action])
    if (action === 'Buffering') await new Promise((resolve) => { finish = resolve })
  }
  p.engine.buffering = true
  group.check()
  group.stalled -= 600
  group.check()
  group.check()
  p.engine.buffering = false
  group.check()
  assert.deepEqual(calls.map(([name]) => name), ['Ready', 'Buffering'])
  finish()
  await wait(1)
  assert.deepEqual(calls.map(([name]) => name), ['Ready', 'Buffering', 'Ready'])
})

test('reconnection checks the existing session first and retries membership only if lost', async (t) => {
  const { group, update, calls, load } = setup(t)
  const p = await load()
  group.reconnect()
  assert.equal(calls.at(-1)[0], 'Ready')
  update('NotInGroup')
  update('NotInGroup')
  assert.deepEqual(calls.slice(2), [['Join', { GroupId: 'room' }]])
  update('GroupJoined', { GroupId: 'room', Participants: ['Lee'] })
  assert.equal(group.returning, false)
  group.leave()
  update('NotInGroup')
  assert.equal(group.error, null)
  assert.equal(p.group, null)
  group.reset('Lost the connection')
  await group.lookUp()
  assert.equal(group.error, null)
})

test('Back cancels a reconnect even if the old Ready fails or times out', async (t) => {
  const { group, client, calls, load } = setup(t)
  const p = await load()
  t.mock.timers.enable({ apis: ['setTimeout'] })
  let fail
  client.syncPlay = (action, body) => {
    calls.push([action, body])
    return action === 'Ready' ? new Promise((resolve, reject) => { fail = reject }) : Promise.resolve()
  }
  group.reconnect()
  p.leave()
  fail(new Error('Connection lost'))
  await Promise.resolve()
  t.mock.timers.tick(20000)
  assert.deepEqual(calls.slice(1).map(([name]) => name), ['Ready', 'SetIgnoreWait'])
  assert.equal(group.returning, false)
  assert.equal(group.canRejoin, true)
})

test('Back wins over the playlist from a Join already sent to the server', async (t) => {
  const { group, load, update, calls } = setup(t)
  const player = await load()
  group.isWaiting = true
  group.reconnect()
  assert.equal(calls.at(-1)[0], 'Join')
  player.leave()
  update('GroupJoined', { GroupId: 'room', Participants: ['Lee'] })
  update('PlayQueue', list())
  await wait(1)
  assert.equal(group.canRejoin, true)
  assert.equal(group.player, null)
  assert.deepEqual(calls.at(-1), ['SetIgnoreWait', { IgnoreWait: true }])
  update('PlayQueue', list(1))
  await wait(1)
  assert.equal(group.player.item.Id, 'b')
})

test('Leave ignores an earlier Join until the viewer deliberately joins again', async (t) => {
  const { group, load, update, calls } = setup(t)
  const player = await load()
  group.isWaiting = true
  group.reconnect()
  assert.equal(calls.at(-1)[0], 'Join')
  group.leave()
  update('GroupJoined', { GroupId: 'room' })
  update('PlayQueue', list(1))
  assert.equal(group.isActive, false)
  assert.equal(player.group, null)
  assert.equal(group.entry, null)
  group.socket.start = async () => true
  const joining = group.join({ GroupId: 'room' })
  await wait(1)
  update('GroupJoined', { GroupId: 'room' })
  await joining
  update('PlayQueue', list(1))
  await wait(1)
  assert.equal(group.isActive, true)
  assert.equal(group.player.item.Id, 'b')
})

test('after Back an older snapshot leaves the current queue intact and the next group selection opens', async (t) => {
  const { group, load, update, calls } = setup(t)
  const player = await load()
  group.isWaiting = true
  group.reconnect()
  assert.equal(calls.at(-1)[0], 'Join')
  player.leave()
  update('GroupJoined', { GroupId: 'room', Participants: ['Lee'] })
  update('PlayQueue', { ...list(1), LastUpdate: date(-100) })
  assert.equal(group.entry.ItemId, 'a')
  assert.equal(group.canRejoin, true)
  assert.equal(group.player, null)
  update('PlayQueue', list(1))
  await wait(1)
  assert.equal(group.isAway, false)
  assert.equal(group.player.item.Id, 'b')
  assert.deepEqual(calls.at(-1), ['SetIgnoreWait', { IgnoreWait: false }])
})

test('a late failed Ready cannot interrupt a newer reconnect', async (t) => {
  const { group, client, calls, load } = setup(t)
  await load()
  const failures = []
  client.syncPlay = (action) => {
    calls.push([action])
    return action === 'Ready' ? new Promise((resolve, reject) => failures.push(reject)) : Promise.resolve()
  }
  group.reconnect()
  group.reconnect()
  failures[0](new Error('Old connection'))
  await Promise.resolve()
  assert.deepEqual(calls.slice(1), [['Ready'], ['Ready']])
  failures[1](new Error('Current connection'))
  await Promise.resolve()
  assert.equal(calls.at(-1)[0], 'Join')
})

function failedPlayer(t, player) {
  tv.sync = player.group
  tv.client = tv.sync.client
  start(new Page())
  t.after(() => { start(new Page()); tv.sync = tv.client = null })
  Player.prototype.giveUp.call(player, 'Couldn’t play this film')
  assert.equal(tv.sync.canRejoin, true)
}

test('Try again follows the group even when the next film starts while the TV is rejoining', async (t) => {
  const { group, calls, load, update } = setup(t)
  failedPlayer(t, await load())
  top().key('ok')
  update('PlayQueue', { ...list(1), Reason: 'NextItem' })
  group.obey({ ...command('Pause', 17, 100), PlaylistItemId: 'two' })
  await wait(1)
  assert.deepEqual(calls.slice(1), [['SetIgnoreWait', { IgnoreWait: true }], ['SetIgnoreWait', { IgnoreWait: false }]])
  assert.equal(group.player.item.Id, 'b')
  assert.equal(group.player.now, 17)
})

test('Try again leaves the TV away when the server cannot bring it back', async (t) => {
  const { group, client, load, warnings } = setup(t)
  failedPlayer(t, await load())
  client.syncPlay = async (action) => { if (action === 'SetIgnoreWait') throw new Error('Disconnected') }
  top().key('ok')
  await wait(1)
  assert.deepEqual(warnings, ['Disconnected'])
  assert.equal(group.player, null)
  assert.equal(group.canRejoin, true)
})

test('a group ending during Try again cancels the return to its film', async (t) => {
  const { group, calls, load, update } = setup(t)
  failedPlayer(t, await load())
  top().key('ok')
  update('GroupLeft')
  await wait(1)
  assert.equal(group.isActive, false)
  assert.equal(group.player, null)
  assert.deepEqual(calls.map(([action]) => action), ['Ready', 'SetIgnoreWait', 'SetIgnoreWait'])
})
