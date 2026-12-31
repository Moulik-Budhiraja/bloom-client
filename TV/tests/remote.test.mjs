import test from 'node:test'
import assert from 'node:assert/strict'
import { wait } from './setup.mjs'

const { app, close, open, start, top, useAccount } = await import('../src/app.js')
const { commands, hear } = await import('../src/remote.js')
const { Device, Devices, Elsewhere } = await import('../src/devices.js')
const { HomePage } = await import('../src/pages.js')
const { Page } = await import('../src/ui.js')
const { report } = await import('../src/session.js')

const words = (el) => el.words || el.children.map(words).join('')
const labels = (menu) => menu.lines.map((line) => words(line.el))
const TICKS = 1e7
const session = (Id, DeviceName, { user = 'ada', device = `d${Id}`, item = 'Dune', type = 'Movie', media = 'Video', at = 0, paused = false, connected = true, ...more } = {}) => ({
  Id, UserId: user, DeviceId: device, DeviceName, SupportsRemoteControl: connected, PlayState: { PositionTicks: at * TICKS, IsPaused: paused },
  NowPlayingItem: item ? { Id: item.toLowerCase(), Name: item, Type: type, MediaType: media, RunTimeTicks: 7200 * TICKS, ...more } : undefined,
})

/** An account on a server that says who's playing what, and keeps what it was asked. */
function setup(t, sessions = []) {
  const kept = { sessions, asked: [] }
  globalThis.fetch = async (url, { method = 'GET', body } = {}) => {
    const { pathname: path, searchParams: query } = new URL(url)
    kept.asked.push({ method, path, query, body: body && JSON.parse(body) })
    const film = (id) => ({ Id: id, Name: id, Type: id.startsWith('song') ? 'Audio' : 'Movie', MediaType: id.startsWith('song') ? 'Audio' : 'Video', RunTimeTicks: 7200 * TICKS })
    const value = path === '/Sessions' ? kept.sessions : path === '/Items' && query.get('ids') ? { Items: query.get('ids').split(',').reverse().map(film) } : /^\/Items\/\w+$/.test(path) ? film(path.slice(7)) : { Items: [] }
    // A film stays about to open.
    if (path.endsWith('/PlaybackInfo')) await new Promise(() => {})
    return { ok: true, text: async () => JSON.stringify(value) }
  }
  kept.told = (start) => kept.asked.filter((x) => x.method === 'POST' && x.path.startsWith(start)).map((x) => x.path)
  useAccount({ base: 'http://server', token: 't', user: 'ada', userName: 'Ada', version: '10.11.0' })
  start(new Page())
  t.after(() => { app.player = null; start(new Page()); useAccount(null); delete globalThis.tizen })
  return kept
}
/** Stands in for a film that's on. */
const playing = (more) => Object.assign({ keys: [], toggle(wanted) { this.keys.push(wanted ? 'play' : 'pause') }, next() { this.keys.push('next') }, seek(to) { this.keys.push(`seek ${to}`) }, leave() { this.keys.push('leave'); app.player = null }, tellSoon() {}, now: 100 }, more)

test('the TV is told only by devices of its own account, whoever else the server lets through', async (t) => {
  setup(t)
  const player = app.player = playing({ after: {} }), ask = (Command, ControllingUserId) => hear({ type: 'Playstate', data: { Command, ControllingUserId } })
  ask('Pause', 'bob')
  ask('Stop', 'bob')
  hear({ type: 'Play', data: { ItemIds: ['one'], PlayCommand: 'PlayNow', ControllingUserId: 'b0b' } })
  await wait(10)
  assert.deepEqual(player.keys, [])
  assert.equal(app.player, player)
  ask('Pause', 'ADA')
  // The server itself, as when someone's time is up.
  ask('Unpause', '00000000-0000-0000-0000-000000000000')
  ask('NextTrack')
  await wait(10)
  assert.deepEqual(player.keys, ['pause', 'play', 'next'])
})
test('what is asked while a film opens is done in that order once it is open', async (t) => {
  setup(t)
  const player = app.player = playing({ isOpening: true }), ask = (Command, more) => hear({ type: 'Playstate', data: { Command, ...more } })
  ask('Pause')
  ask('Seek', { SeekPositionTicks: 90 * TICKS })
  await wait(120)
  ask('Unpause')
  assert.deepEqual(player.keys, [])
  player.isOpening = false
  await wait(250)
  assert.deepEqual(player.keys, ['pause', 'seek 90', 'play'])
  player.isOpening = true
  ask('Pause')
  ask('Stop')
  await wait(250)
  assert.equal(player.keys.pop(), 'leave')
})
test('films sent to the TV begin where the other device was, with the rest after them', async (t) => {
  setup(t)
  hear({ type: 'Play', data: { ItemIds: ['zero', 'one', 'song', 'two'], StartIndex: 1, StartPositionTicks: 600 * TICKS, PlayCommand: 'PlayNow', ControllingUserId: 'ada' } })
  await wait(10)
  assert.equal(app.player.item.Id, 'one')
  assert.deepEqual(app.player.queue.map((x) => x.Id), ['two'])
  assert.equal(app.player.now, 600)
  app.player.isGone = true
  clearInterval(app.player.timer)
  app.player = null
})
test('music sent to the TV leaves a film alone, and is explained when nothing is on', async (t) => {
  setup(t)
  const ask = () => hear({ type: 'Play', data: { ItemIds: ['song'], PlayCommand: 'PlayNow' } })
  app.player = playing()
  ask()
  await wait(10)
  assert.deepEqual(app.player.keys, [])
  app.player = null
  ask()
  await wait(10)
  assert.match(words(top().el), /only plays videos/)
})
test('tracks and the volume can be set from elsewhere, and the volume is said as it is', async (t) => {
  const kept = setup(t), picked = []
  assert.ok(!commands().includes('SetVolume'))
  let loud = 12, silent = true
  globalThis.tizen = { tvaudiocontrol: { getVolume: () => loud, setVolume: (to) => { loud = to }, isMute: () => silent, setMute: (on) => { silent = on }, setVolumeUp: () => { loud++ }, setVolumeDown: () => { loud-- } } }
  assert.ok(commands().includes('SetVolume'))
  app.player = playing({ session: { audios: [{ Index: 1 }, { Index: 2 }], subtitles: [{ Index: 3 }] }, pickAudio: (x) => picked.push(x.Index), pickSubtitle: (x) => picked.push(x && x.Index), drawOptions() {} })
  const ask = (Name, Arguments) => hear({ type: 'GeneralCommand', data: { Name, Arguments } })
  ask('SetVolume', { Volume: '30' })
  assert.deepEqual([loud, silent], [30, false])
  ask('VolumeUp')
  ask('ToggleMute')
  assert.deepEqual([loud, silent], [31, true])
  ask('SetAudioStreamIndex', { Index: '2' })
  ask('SetAudioStreamIndex', { Index: '9' })
  ask('SetSubtitleStreamIndex', { Index: '3' })
  ask('SetSubtitleStreamIndex', { Index: '-1' })
  ask('SetSubtitleStreamIndex', {})
  await wait(10)
  assert.deepEqual(picked, [2, 3, null])
  await report({ item: { Id: 'dune' }, source: { Id: 's' } }, 'progress', { time: 5, isPaused: false })
  const { body } = kept.asked.pop()
  assert.deepEqual([body.VolumeLevel, body.IsMuted], [31, true])
})
test('only other devices of the same account are shown, also to an administrator', async (t) => {
  const kept = setup(t, [session('1', 'iPhone', { user: 'A-da' }), session('2', 'Bobs MacBook Pro', { user: 'bob' }), session('3', 'TV', { device: null })])
  kept.sessions[2].DeviceId = app.client.deviceId
  assert.deepEqual((await app.client.sessions()).map((x) => x.DeviceName), ['iPhone'])
})
test('a place counts on between two answers of the server, and a pause holds until the device follows', () => {
  const at = 1000000, device = new Device(session('1', 'iPhone', { at: 100 }), at), hear = (seconds, more) => device.hear(session('1', 'iPhone', more), at + seconds * 1000), place = (seconds) => Math.round(device.position(at + seconds * 1000))
  assert.equal(place(4), 104)
  hear(8, { at: 100 })
  assert.equal(place(9), 109)
  hear(12, { at: 110 })
  assert.equal(place(12), 112)
  hear(20, { at: 900 })
  assert.equal(place(21), 901)
  device.pause(true, at + 22000)
  hear(23, { at: 900 })
  assert.deepEqual([device.isPaused, place(60)], [true, 902])
  hear(40, { at: 918 })
  assert.deepEqual([device.isPaused, place(41)], [false, 919])
})
test('the bar says what is on elsewhere, and its menu steers it', async (t) => {
  const kept = setup(t)
  const home = new HomePage(), { devices } = app, bar = () => home.bar.list.map((x) => words(x.el))
  home.load = () => {}
  start(home)
  assert.deepEqual(bar().filter(Boolean), ['Home', 'Explore', 'Downloads', 'SyncPlay', 'A'])
  for (let i = 0; i < 4; i++) home.key('right')
  assert.equal(words(home.bar.list[home.bar.at].el), 'SyncPlay')
  devices.isOn = true
  devices.take([session('1', 'iPad', { paused: true, item: 'Sicario' }), session('2', 'iPhone', { at: 3661 })])
  assert.deepEqual(bar().filter(Boolean), ['Home', 'Explore', 'Downloads', 'Playing on iPhone', 'SyncPlay', 'A'])
  // The focus stays where it was.
  assert.equal(words(home.bar.list[home.bar.at].el), 'SyncPlay')
  home.key('left')
  home.key('ok')
  const menu = top()
  assert.ok(menu instanceof Elsewhere)
  assert.equal(words(menu.title), 'Dune')
  assert.equal(words(menu.status), 'On iPhone · 1:01:01 of 2:00:00')
  assert.deepEqual(labels(menu), ['Play here', 'Pause', 'Stop', 'Sicario on iPad'])
  menu.key('down')
  menu.key('ok')
  assert.deepEqual(labels(menu).slice(0, 2), ['Play here', 'Play'])
  assert.equal(menu.line.action, 'pause')
  await wait(5)
  assert.deepEqual(kept.told('/Sessions/2'), ['/Sessions/2/Playing/Pause'])
  menu.key('down')
  menu.key('ok')
  // With that over, the other one is what's left.
  assert.equal(words(menu.title), 'Sicario')
  devices.take([])
  await wait(5)
  assert.equal(top(), menu)
  devices.take([], Date.now() + 6000)
  assert.equal(top(), home)
  assert.deepEqual(bar().filter(Boolean), ['Home', 'Explore', 'Downloads', 'SyncPlay', 'A'])
})
test('Play here goes on from the same place and stops the other device', async (t) => {
  const kept = setup(t), { devices } = app
  devices.isOn = true
  devices.take([session('1', 'iPhone', { at: 1800 })])
  open(new Elsewhere())
  top().key('ok')
  await wait(15)
  assert.equal(app.player.item.Id, 'dune')
  assert.equal(Math.round(app.player.now), 1800)
  assert.deepEqual(kept.told('/Sessions/1'), ['/Sessions/1/Playing/Stop'])
  assert.ok(!(top() instanceof Elsewhere))
  // The server hasn't heard yet that it's over there.
  devices.take([session('1', 'iPhone', { at: 1801 })])
  assert.deepEqual(devices.list, [])
  app.player.isGone = true
  clearInterval(app.player.timer)
})
test('a device that was switched off goes, though the server still has it playing', (t) => {
  setup(t)
  const { devices } = app, start = Date.now(), off = session('1', 'iPhone', { at: 100 }), held = session('2', 'iPad', { at: 50, paused: true })
  for (let seconds = 0; seconds <= 44; seconds += 4) devices.take([off, held], start + seconds * 1000)
  assert.equal(devices.list.length, 2)
  devices.take([off, held], start + 46000)
  devices.take([off, held], start + 52000)
  assert.deepEqual(devices.list.map((x) => x.name), ['iPad'])
  devices.take([session('1', 'iPhone', { at: 110 }), held], start + 60000)
  assert.deepEqual(devices.list.map((x) => x.name), ['iPad', 'iPhone'])
})
test('Play here takes over what is on by then', async (t) => {
  const kept = setup(t), { devices } = app
  devices.isOn = true
  devices.take([session('1', 'iPhone', { item: 'One', at: 7000 })])
  open(new Elsewhere())
  top().key('ok')
  devices.take([session('1', 'iPhone', { item: 'Two', at: 12 })])
  await wait(25)
  assert.deepEqual([app.player.item.Id, Math.round(app.player.now)], ['two', 12])
  assert.deepEqual(kept.told('/Sessions/1'), ['/Sessions/1/Playing/Stop'])
  app.player.isGone = true
  clearInterval(app.player.timer)
})
test('music can be steered but not taken over, and an app without a line only be taken over', async (t) => {
  setup(t)
  app.devices.take([session('1', 'iPhone', { item: 'Song', type: 'Audio', media: 'Audio', Artists: ['Someone'] })])
  open(new Elsewhere())
  assert.deepEqual(labels(top()), ['Pause', 'Stop'])
  assert.match(words(top().status), /^Someone · On iPhone/)
  close()
  app.devices.list = []
  app.devices.take([session('2', 'Old TV', { connected: false })])
  open(new Elsewhere())
  assert.deepEqual(labels(top()), ['Play here'])
})
