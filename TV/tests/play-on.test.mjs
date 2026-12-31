import test from 'node:test'
import assert from 'node:assert/strict'
import { wait } from './setup.mjs'

const { app, close, open, start, top, useAccount } = await import('../src/app.js')
const { Elsewhere, playOn } = await import('../src/devices.js')
const { hear } = await import('../src/remote.js')
const { HomePage } = await import('../src/pages.js')
const { play } = await import('../src/player.js')
const { Page } = await import('../src/ui.js')
const { prefs } = await import('../src/preferences.js')

const ticks = 1e7
const words = (el) => el.words || el.children.map(words).join('')
const labels = () => top().lines.map((x) => words(x.el))
const device = (name, more = {}) => ({ Id: name.toLowerCase(), UserId: 'a-dA', DeviceId: 'd' + name, DeviceName: name, SupportsRemoteControl: true, PlayableMediaTypes: ['Video'], ...more })
const film = { Id: 'film', Name: 'Dune', Type: 'Movie', MediaType: 'Video', UserData: { PlaybackPositionTicks: 100 * ticks } }
const track = (id) => ({ Id: id, Name: id, Type: 'Audio', MediaType: 'Audio', RunTimeTicks: 300 * ticks })
const account = { user: 'ada', userName: 'Ada', token: 't', version: '10.11', base: 'http://server' }
function setup(t, ...sessions) {
  const requests = []
  globalThis.fetch = async (url, { method, body }) => {
    const { pathname, searchParams } = new URL(url)
    if (method === 'POST' && pathname.startsWith('/Sessions/')) requests.push({ path: pathname, query: Object.fromEntries(searchParams), body: body && JSON.parse(body) })
    const data = pathname === '/Sessions' ? sessions : { Items: [] }
    return { ok: true, text: async () => JSON.stringify(data) }
  }
  useAccount(account)
  start(new Page())
  app.devices.take(sessions)
  t.after(() => { start(new Page()); useAccount(null); delete globalThis.Audio })
  return requests
}

test('Play on shows only this account’s compatible devices and sends the selected episode, position and queue', async (t) => {
  const tv = device('TV')
  const requests = setup(t, device('Mac'), tv, device('Other', { UserId: 'bob' }), device('Unknown', { UserId: null }),
    device('Speaker', { PlayableMediaTypes: ['Audio'] }), device('Offline', { SupportsRemoteControl: false }))
  tv.DeviceId = app.client.deviceId.toUpperCase()
  playOn({ ...film, Type: 'Episode', SeriesName: 'Dune', ParentIndexNumber: 2, IndexNumber: 3 }, { queue: [{ Id: 'next' }] })
  await wait(5)
  assert.deepEqual(labels(), ['Mac', 'Refresh'])
  assert.match(words(top().status), /Dune · S2 E3/)
  top().key('ok')
  top().key('ok')
  await wait(5)
  assert.equal(requests.length, 1)
  assert.equal(requests[0].path, '/Sessions/mac/Playing')
  assert.deepEqual(requests[0].query, { playCommand: 'PlayNow', itemIds: 'film,next', startPositionTicks: String(100 * ticks) })
  assert.equal(app.devices.target, null)
  assert.equal(app.pages.length, 1)
  playOn(track('song'))
  await wait(5)
  assert.deepEqual(labels(), ['Speaker', 'Refresh'])
})

test('the bar chooses a device until switched back, including playback from the start and a bounded queue', async (t) => {
  const mac = device('Mac'), requests = setup(t, mac)
  const home = new HomePage()
  home.load = () => {}
  start(home)
  const pick = () => home.bar.elsewhere.run()
  assert.equal(home.bar.elsewhere.words, 'Play on')
  pick()
  await wait(5)
  top().key('down')
  top().key('ok')
  assert.equal(top(), home)
  assert.equal(home.bar.elsewhere.words, 'Play on Mac')
  await play(film, { from: 0, queue: Array.from({ length: 130 }, (_, i) => ({ Id: String(i) })) })
  assert.equal(requests[0].query.startPositionTicks, '0')
  assert.equal(requests[0].query.itemIds.split(',').length, 100)
  assert.equal(app.player, null)
  pick()
  await wait(5)
  top().key('up')
  top().key('ok')
  assert.equal(app.devices.target, null)
})

test('Play on rechecks the destination and the local account before sending', async (t) => {
  const mac = device('Mac'), requests = setup(t, mac)
  playOn(film)
  await wait(5)
  mac.UserId = 'bob'
  top().key('ok')
  await wait(5)
  assert.match(words(top().el), /Couldn’t play on Mac/)
  close()
  await wait(5)
  assert.deepEqual(labels(), ['Refresh'])
  mac.UserId = 'ada'
  top().key('ok')
  await wait(5)
  top().key('ok')
  useAccount({ ...account, user: 'bob' })
  await wait(5)
  assert.deepEqual(requests, [])
})

const episode = () => device('Phone', {
  NowPlayingItem: { Id: 'one', Type: 'Episode', Name: 'One', RunTimeTicks: 1000 * ticks, MediaStreams: [
    { Index: 0, Type: 'Audio', Language: 'eng' }, { Index: 1, Type: 'Audio', Language: 'spa' }, { Index: 8, Type: 'Subtitle', Language: 'eng' },
  ] },
  PlayState: { IsPaused: true, CanSeek: true, PositionTicks: 30 * ticks, VolumeLevel: 98, IsMuted: false, AudioStreamIndex: 0, SubtitleStreamIndex: 8 },
  SupportedCommands: ['SetAudioStreamIndex', 'SetSubtitleStreamIndex', 'SetVolume', 'Mute', 'Unmute'],
})
function choose(key, index = 0) {
  const menu = top(), line = menu.lines.find((x) => x.action === key)
  assert.ok(line, key)
  menu.focus(line)
  while (line.at) menu.key('left')
  for (let i = 0; i < index; i++) menu.key('right')
  menu.key('ok')
}

test('skip, seek, previous and next affect the other device, and late server replies can’t undo a skip', (t) => {
  const phone = episode(), requests = setup(t, phone)
  open(new Elsewhere())
  choose('seek')
  app.devices.take([phone])
  assert.equal(app.devices.first.position(), 30 - prefs.skipBack)
  top().key('right')
  top().key('ok')
  const seek = top()
  seek.key('down')
  seek.key('right')
  seek.key('ok')
  seek.key('up')
  seek.key('ok')
  assert.equal(app.devices.first.position(), 31 - prefs.skipBack)
  assert.deepEqual(requests.map((r) => Number(r.query.seekPositionTicks)), [(30 - prefs.skipBack) * ticks, (31 - prefs.skipBack) * ticks])
  choose('tracks')
  top().key('right')
  top().key('ok')
  assert.deepEqual(requests.slice(2).map((r) => r.path), ['/Sessions/phone/Playing/PreviousTrack', '/Sessions/phone/Playing/NextTrack'])
  choose('seek')
  top().key('ok')
  top().key('ok')
  assert.equal(app.devices.first.position(), 0)
})

test('volume, mute, audio and subtitles reflect supported commands, current choices and unavailable devices', (t) => {
  const phone = episode(), requests = setup(t, phone)
  open(new Elsewhere())
  choose('volume', 1)
  assert.match(words(top().line.el), /Volume 100%/)
  top().key('right')
  top().key('ok')
  assert.match(words(top().line.el), /Unmute/)
  choose('Audio', 1)
  assert.match(words(top().line.el), /Spanish ✓/)
  top().focus(top().lines.find((x) => x.action === 'Subtitles'))
  top().key('left')
  top().key('ok')
  assert.match(words(top().line.el), /Off ✓/)
  assert.ok(requests.every((r) => r.path === '/Sessions/phone/Command'))
  assert.deepEqual(requests.map((r) => r.body), [
    { Name: 'SetVolume', Arguments: { Volume: '100' } }, { Name: 'Mute', Arguments: {} },
    { Name: 'SetAudioStreamIndex', Arguments: { Index: '1' } }, { Name: 'SetSubtitleStreamIndex', Arguments: { Index: '-1' } },
  ])
  app.devices.take([{ ...phone, SupportsRemoteControl: false }])
  assert.deepEqual(labels(), ['Play here'])
})

test('a seek that was still being chosen is discarded if another episode has started', (t) => {
  const phone = episode(), requests = setup(t, phone)
  open(new Elsewhere())
  choose('seek', 1)
  app.devices.take([{ ...phone, NowPlayingItem: { ...phone.NowPlayingItem, Id: 'two' } }])
  top().key('ok')
  assert.deepEqual(requests, [])
})

test('incoming commands steer music on this TV and cannot be bounced to a selected device', async (t) => {
  const phone = episode(), requests = setup(t, phone), done = []
  app.devices.choose(phone)
  app.listener = {
    seek(x) { done.push(x) }, toggle(play) { done.push(play) }, previous() { done.push('previous') }, leave() { app.listener = null },
  }
  const send = (Command, more) => hear({ type: 'Playstate', data: { ControllingUserId: 'ada', Command, ...more } })
  send('Seek', { SeekPositionTicks: 20 * ticks })
  send('Pause')
  send('PreviousTrack', { ControllingUserId: 'bob' })
  await wait(5)
  assert.deepEqual(done, [20, false])
  send('Stop')
  assert.equal(app.listener, null)
  app.client.byId = async () => [film]
  app.client.playbackInfo = async () => new Promise(() => {})
  hear({ type: 'Play', data: { ControllingUserId: 'ada', ItemIds: ['film'] } })
  await wait(5)
  assert.equal(app.player.item.Id, 'film')
  assert.deepEqual(requests, [])
})

function audioTV() {
  globalThis.Audio = class {
    pause() {}
    play() { this.onloadedmetadata(); this.onplaying() }
    load() {}
    removeAttribute() {}
  }
  app.client.byId = async (ids) => ids.map(track)
  app.client.item = async (id) => track(id)
  app.client.playbackInfo = async (id) => ({ PlaySessionId: 'one', MediaSources: [{ Id: id, SupportsDirectPlay: true, Container: 'mp3' }] })
}

test('Play here takes over music with its position and the rest of the queue', async (t) => {
  const phone = device('Phone', {
    PlayableMediaTypes: ['Audio'], NowPlayingItem: track('song'), PlayState: { PositionTicks: 40 * ticks, IsPaused: true },
    NowPlayingQueue: [{ Id: 'previous' }, { Id: 'song' }, { Id: 'finale' }],
  })
  const requests = setup(t, phone)
  audioTV()
  app.devices.choose(phone)
  open(new Elsewhere())
  top().key('ok')
  await wait(10)
  assert.equal(app.devices.target, null)
  assert.equal(app.listener.now, 40)
  assert.equal(app.listener.at, 1)
  assert.deepEqual(app.listener.queue.map((x) => x.item.Id), ['previous', 'song', 'finale'])
  assert.equal(requests[0].path, '/Sessions/phone/Playing/Stop')
})

test('the local music queue can be started and extended by another device on the same account', async (t) => {
  const phone = device('Phone', { PlayableMediaTypes: ['Audio'] }), requests = setup(t, phone)
  audioTV()
  app.devices.choose(phone)
  const send = (how, id, who = 'ada') => hear({ type: 'Play', data: { PlayCommand: how, ItemIds: [id], ControllingUserId: who } })
  send('PlayNow', 'song')
  await wait(5)
  send('PlayLast', 'finale')
  send('PlayNext', 'next')
  send('PlayNext', 'foreign', 'bob')
  await wait(5)
  assert.deepEqual(app.listener.queue.map((x) => x.item.Id), ['song', 'next', 'finale'])
  assert.ok(!requests.some((x) => x.path === '/Sessions/phone/Playing'))
})

test('a failed lookup can be retried and leaving the picker cancels an outstanding send', async (t) => {
  const mac = device('Mac'), requests = setup(t, mac)
  app.client.sessions = async () => { throw new Error() }
  playOn(film)
  await wait(5)
  assert.deepEqual(labels(), ['Try again'])
  app.client.sessions = async () => [mac]
  top().key('ok')
  await wait(5)
  assert.deepEqual(labels(), ['Mac', 'Refresh'])
  top().key('ok')
  close()
  await wait(5)
  assert.deepEqual(requests, [])
})

test('a stale remote control cannot send commands after switching accounts', async (t) => {
  const phone = episode(), requests = setup(t, phone)
  const { devices } = app, target = devices.first
  useAccount({ ...account, user: 'bob' })
  devices.toggle(target)
  devices.seek(target, 5)
  devices.command(target, 'SetVolume', 'VolumeLevel', 3)
  devices.stop(target)
  await wait(5)
  assert.deepEqual(requests, [])
})
