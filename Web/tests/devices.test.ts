import { serve, wait } from './setup'
import { effect } from '@preact/signals'
import assert from 'node:assert/strict'
import { test } from 'node:test'
import type { RemoteSession } from '../src/api/types'
import { playback } from '../src/player/playback'
import * as accounts from '../src/state/accounts'
import { devices, go, startApp } from '../src/state/app'
import { RemotePlayer } from '../src/state/remote'
import { route, startRouter } from '../src/state/router'
import { showsFooter } from '../src/ui/bar'

const one = (Id: string, DeviceName: string, { user = 'ada', item = 'dune' as string | null, at = 0, paused = false, volume = 50, connected = true, type = 'Movie' } = {}): RemoteSession => ({
  Id, UserId: user, DeviceName, DeviceId: `d${Id}`, SupportsRemoteControl: connected, PlayableMediaTypes: ['Video'], SupportedCommands: ['SetVolume'],
  NowPlayingItem: item ? { Id: item, Name: item, Type: type, RunTimeTicks: 72_000_000_000 } : undefined, PlayState: { PositionTicks: at * 1e7, CanSeek: true, IsPaused: paused, VolumeLevel: volume },
})
let sessions: RemoteSession[] = []
const requests = serve((request) => (request.path === '/Sessions' ? sessions : /\/Items\/(dune|sicario)$/.test(request.path) ? { Id: request.path.split('/').at(-1), Name: 'Film', Type: 'Movie', RunTimeTicks: 72_000_000_000 } : new Response(null, { status: 204 })))
const told = (path: string) => requests.filter((request) => request.path === path)

startRouter()
startApp()
accounts.add({ User: { Id: 'ada', Name: 'Ada' }, AccessToken: 'token-a' } as never)
await wait(30)

test('it counts on between two answers of the server', () => {
  const start = 1_000_000, player = new RemotePlayer(one('1', 'TV', { at: 100 }), start), at = (seconds: number) => player.position(start + seconds * 1000)
  const hear = (seconds: number, more: Parameters<typeof one>[2]) => player.hear(one('1', 'TV', more), start + seconds * 1000)
  assert.equal(at(4), 104)
  hear(5, { at: 100 })
  assert.equal(at(6), 106)
  // From somewhere since it was last asked, so it's nothing new.
  hear(10, { at: 108 })
  assert.equal(at(10), 110)
  hear(15, { at: 80 })
  assert.equal(at(15), 80)
  hear(20, { at: 900 })
  assert.equal(at(20), 900)
  hear(25, { at: 902, paused: true })
  assert.equal(at(60), 902)
  hear(65, { at: 7190 })
  assert.equal(at(500), 7200)
  hear(505, { at: 3, item: 'sicario' })
  assert.equal(at(505), 3)
})
test('what was asked for holds until the device follows, but not forever', () => {
  const start = 1_000_000, before = one('1', 'TV', { at: 100 }), player = new RemotePlayer(before, start)
  player.pause(true, start + 5000)
  player.setVolume(20, start + 5000)
  player.hear(before, start + 6000)
  assert.deepEqual([player.isPaused, player.volume, player.position(start + 7000)], [true, 20, 105])
  player.hear(before, start + 14_000)
  assert.deepEqual([player.isPaused, player.volume], [false, 50])
  player.seek(3000, start + 20_000)
  player.hear(one('1', 'TV', { at: 118 }), start + 21_000)
  assert.equal(player.position(start + 21_000), 3001)
  player.hear(one('1', 'TV', { at: 3002 }), start + 23_000)
  assert.equal(player.position(start + 23_000), 3003)
})
test('what shows a device is drawn again when that changes', () => {
  const start = 1_000_000, player = new RemotePlayer(one('1', 'TV', { at: 100 }), start), drawn: string[] = []
  const stop = effect(() => { const looks = `${player.isPaused ? 'paused' : 'playing'} ${player.volume} ${Math.round(player.position(start))}`; if (looks !== drawn.at(-1)) drawn.push(looks) })
  player.pause(true, start)
  player.setVolume(20, start)
  player.seek(300, start)
  player.hear(one('1', 'TV', { at: 300, paused: true, volume: 20 }), start + 1000)
  player.hear(one('1', 'TV', { at: 300, volume: 60 }), start + 2000)
  assert.deepEqual(drawn, ['playing 50 100', 'paused 50 100', 'paused 20 100', 'paused 20 300', 'playing 60 300'])
  stop()
})
test("other people's devices are left out, also for an administrator", async () => {
  sessions = [one('1', 'TV', { user: 'AD-A' }), one('2', 'Bobs MacBook Pro', { user: 'bob' }), one('3', 'iPad', { item: null }), one('4', 'Old TV', { connected: false })]
  await devices.refresh()
  assert.deepEqual(devices.available.value.map((it) => it.DeviceName), ['TV', 'iPad'])
  assert.deepEqual(devices.playing.value.map((it) => [it.deviceName, it.canControl]), [['TV', true], ['Old TV', false]])
  devices.forget()
})
test('the bar shows what is on elsewhere, and can be put away', () => {
  const start = Date.now() + 20_000, bar = () => devices.bar.value
  assert.equal(showsFooter(), false)
  devices.take([one('1', 'iPad', { paused: true }), one('2', 'TV')], start)
  assert.equal(bar()?.deviceName, 'TV')
  assert.equal(showsFooter(), true)
  // Playing something here still plays it here.
  assert.equal(devices.target.value, null)
  devices.putAway()
  assert.equal(bar()?.deviceName, 'iPad')
  devices.putAway()
  assert.equal(bar(), null)
  assert.equal(showsFooter(), false)
  devices.forget()
  devices.take([one('2', 'TV', { item: null })], start)
  devices.choose(devices.available.value[0])
  assert.deepEqual([bar()?.deviceName, bar()?.item], ['TV', undefined])
  devices.forget()
})
test('the page stays through the next episode and leaves at the end', async () => {
  const start = Date.now()
  devices.take([one('1', 'TV', { item: 'one', type: 'Episode' })], start)
  go({ page: 'elsewhere' })
  await wait(20)
  assert.equal(route.value.page, 'elsewhere')
  assert.equal(showsFooter(), false)
  devices.take([one('1', 'TV', { item: null })], start + 2000)
  devices.take([one('1', 'TV', { item: 'two', type: 'Episode' })], start + 4000)
  await wait(20)
  assert.deepEqual([route.value.page, devices.shown.value?.item?.Id], ['elsewhere', 'two'])
  devices.take([], start + 9000)
  devices.take([], start + 14_000)
  await wait(20)
  assert.equal(route.value.page, 'home')
  devices.forget()
})
test('a device that was switched off goes, though the server still has it playing', () => {
  const start = Date.now(), off = one('1', 'TV', { at: 100 }), held = one('2', 'iPad', { at: 50, paused: true })
  for (let seconds = 0; seconds <= 44; seconds += 4) devices.take([off, held], start + seconds * 1000)
  assert.equal(devices.playing.value.length, 2)
  devices.take([off, held], start + 46_000)
  devices.take([off, held], start + 52_000)
  // What's paused is allowed to stand still.
  assert.deepEqual(devices.playing.value.map((it) => it.deviceName), ['iPad'])
  devices.take([one('1', 'TV', { at: 110 }), held], start + 60_000)
  assert.deepEqual(devices.playing.value.map((it) => it.deviceName), ['iPad', 'TV'])
  devices.forget()
})
test('stopping one device moves the page on to the other, and stopping that closes it', async () => {
  devices.take([one('3', 'TV'), one('4', 'iPad', { paused: true })])
  go({ page: 'elsewhere' })
  await wait(20)
  devices.stop(devices.shown.value!)
  await wait(20)
  assert.deepEqual([route.value.page, devices.shown.value?.deviceName], ['elsewhere', 'iPad'])
  devices.stop(devices.shown.value!)
  await wait(20)
  assert.equal(route.value.page, 'home')
  devices.forget()
})
test('commands go to the device that is shown, and a drag is one change of volume', async () => {
  devices.take([one('1', 'TV'), one('2', 'iPad', { paused: true })])
  const ipad = devices.playing.value[1]
  devices.pick(ipad)
  devices.togglePlay(ipad)
  devices.seek(ipad, 60)
  for (let volume = 20; volume <= 40; volume++) devices.setVolume(ipad, volume)
  assert.equal(devices.shown.value?.isPaused, false)
  await wait(160)
  assert.equal(told('/Sessions/2/Playing/Unpause').length, 1)
  assert.equal(told('/Sessions/2/Playing/Seek')[0].query.get('seekPositionTicks'), '600000000')
  assert.equal(told('/Sessions/2/Command').length, 1)
  devices.forget()
})
test('Play here takes over what is on by then', async () => {
  devices.take([one('5', 'TV', { item: 'dune', at: 7000 })])
  const [player] = devices.playing.value, taking = devices.playHere(player)
  // It ends while the server is still asked about it.
  devices.take([one('5', 'TV', { item: 'sicario', at: 12 })])
  await taking
  await wait(30)
  const [first, ...more] = requests.slice(-20).filter((request) => request.path.endsWith('/PlaybackInfo'))
  assert.deepEqual([first.path, Math.round(first.body.StartTimeTicks / 1e7), more.length], ['/Items/sicario/PlaybackInfo', 12, 0])
  assert.equal(told('/Sessions/5/Playing/Stop').length, 1)
  playback.stop()
  devices.forget()
  requests.length = 0
})
test('Play here takes it over from the same place', async () => {
  sessions = [one('1', 'TV', { at: 1800 })]
  await devices.refresh()
  devices.choose(devices.available.value[0])
  go({ page: 'elsewhere' })
  await wait(20)
  await devices.playHere(devices.shown.value!)
  await wait(30)
  assert.equal(devices.target.value, null)
  assert.equal(told('/Sessions/1/Playing/Stop').length, 1)
  // The player opened over the page that was there before, and going back from this one didn't close it.
  assert.equal(playback.showsPlayer.value, true)
  assert.equal(route.value.page, 'home')
  const start = told('/Items/dune/PlaybackInfo')[0].body.StartTimeTicks / 1e7
  assert.ok(start >= 1800 && start < 1805, `${start}`)
  // The server hasn't heard yet that it's over there.
  devices.take([one('1', 'TV', { at: 1801 })])
  assert.equal(devices.playing.value.length, 0)
  playback.stop()
  devices.forget()
})
