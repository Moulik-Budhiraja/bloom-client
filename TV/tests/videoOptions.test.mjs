import test from 'node:test'
import assert from 'node:assert/strict'
import { FakePlane, wait } from './setup.mjs'
const { app, start } = await import('../src/app.js')
const { useClient } = await import('../src/art.js')
const { play } = await import('../src/player.js')
const { prefs } = await import('../src/preferences.js')
const { ElementEngine } = await import('../src/engines.js')
const { Page } = await import('../src/ui.js')
const { makeSession, pick, pickedFor } = await import('../src/session.js')

const words = (el) => (el.words || '') + el.children.map(words).join('')
const labels = () => app.player.options.list.map((x) => words(x.el))
const choose = (label) => {
  const at = labels().indexOf(label)
  assert.ok(at >= 0, label + ' in ' + labels().join(', '))
  app.player.options.at = at
  app.player.key('ok')
}
async function until(ready) {
  for (let i = 0; !ready() && i < 300; ++i) await wait(5)
  assert.ok(ready())
}
let sequence = 0
function tv(t, manage = true) {
  const plane = new FakePlane(), calls = [], requests = [], reports = []
  const streams = [{ Type: 'Video', Index: 0, Width: 1920, Height: 1080, Codec: 'h264' }, { Type: 'Audio', Index: 1, Codec: 'aac' },
    ...['eng', 'fre', 'ita'].map((Language, i) => ({ Type: 'Subtitle', IsExternal: true, Language, Index: i + 2, Codec: 'srt' }))]
  const versions = ['First', 'Second'].map((Id) => ({ Id, Name: Id, DefaultAudioStreamIndex: 1, DefaultSubtitleStreamIndex: -1, MediaStreams: streams, SupportsDirectPlay: true, Container: 'mp4' }))
  const movie = (id) => ({ Id: id, Name: id, Type: 'Movie', RunTimeTicks: 1000e7 })
  plane.setSpeed = (rate) => calls.push(rate)
  plane.setDisplayMethod = (mode) => calls.push(mode)
  globalThis.webapis = { avplay: plane }
  app.account = { user: 'test' + ++sequence, server: 'server' }
  app.client = {
    base: 'http://server', user: app.account.user, forget() {}, url: (path) => path,
    async remoteImages() { return [] },
    async item(id) { return { ...movie(id), MediaSources: versions } },
    async playbackInfo(id, options) { requests.push({ id, options }); return { PlaySessionId: id, MediaSources: versions } },
    async me() { return { Policy: { EnableSubtitleManagement: manage } } },
    async segments() { return [] },
    async post(path, body) {
      if (/RemoteSearch/.test(path)) {
        calls.push(path)
        streams.push({ Type: 'Subtitle', Index: 7, Codec: 'srt', Language: 'spa', IsExternal: true })
      } else reports.push(body)
    },
    async get(path) {
      if (/RemoteSearch/.test(path)) { calls.push(path); return [{ Name: 'Spanish subtitles', Id: 'Test / 1', IsHashMatch: true }] }
      return { TrackEvents: [{ StartPositionTicks: 0, EndPositionTicks: 10e7, Text: path.includes('/3/0/') ? 'Bonjour' : 'Hello' }] }
    },
  }
  useClient(app.client)
  start(new Page())
  t.after(async () => {
    if (app.player) app.player.leave()
    await wait(5)
    prefs.cinemaMode = false
    delete globalThis.BloomTV
    delete globalThis.webapis
    app.client = app.account = app.devices = app.sync = null
  })
  const playing = (id) => until(() => app.player && app.player.item.Id === id && plane.state === 'PLAYING')
  const begin = async (options = {}) => {
    play(movie('movie'), options)
    await playing('movie')
    app.player.show('options')
    return app.player
  }
  return { plane, movie, calls, requests, reports, playing, begin }
}

test('Samsung limits speed to supported choices, preserves it while reopening and reports the rate', async (t) => {
  const { begin, calls, reports, plane } = tv(t), player = await begin()
  choose('Speed')
  assert.deepEqual(labels(), ['1×', '2×', '4×'])
  choose('2×')
  assert.equal(calls.at(-1), 2)
  assert.equal(reports.at(-1).PlaybackRate, 2)
  player.key('back')
  choose('Picture')
  choose('Stretch')
  assert.equal(calls.at(-1), 'PLAYER_DISPLAY_MODE_FULL_SCREEN')
  player.key('back')
  plane.at = 143000
  choose('Version')
  choose('Second · 1080p · H264')
  await until(() => player.session.source.Id === 'Second' && plane.state === 'PLAYING')
  assert.equal(player.now, 143)
  assert.deepEqual(calls.slice(-2), ['PLAYER_DISPLAY_MODE_FULL_SCREEN', 2])
  plane.setSpeed = () => { throw new Error('Unsupported') }
  assert.equal(player.setSpeed(4), false)
  assert.equal(player.speed, 2)
  player.group = {}
  assert.deepEqual(player.speeds, [])
  player.group = null
  player.session.isDirect = false
  assert.deepEqual(player.speeds, [])
  player.session.isDirect = true
})

test('Android passes fractional rates and fit to the active native player, not SyncPlay', (t) => {
  const calls = []
  globalThis.BloomTV = { open() {}, speed: (...args) => calls.push(args), picture: (...args) => calls.push(args), close() {} }
  t.after(() => { delete globalThis.BloomTV })
  const engine = new ElementEngine({})
  engine.open('video', {})
  const { number } = engine.video
  assert.deepEqual(engine.speeds(), [0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4])
  assert.ok(engine.speed(1.25))
  assert.ok(engine.picture('Fill'))
  assert.equal(engine.adjustRate(1.025), false)
  assert.deepEqual(calls, [[number, 1.25], [number, 'Fill']])
  engine.close()
})

test('the chosen version and tracks survive trailers and missing versions never play a different cut', async (t) => {
  const { plane, requests, movie, playing } = tv(t)
  prefs.cinemaMode = true
  app.client.intros = async () => [{ ...movie('preview'), Type: 'Trailer' }]
  play(movie('movie'), { source: 'Second', subtitle: 3, audio: 1 })
  await playing('preview')
  plane.on.onstreamcompleted()
  await playing('movie')
  assert.equal(requests.at(-1).options.MediaSourceId, 'Second')
  assert.equal(app.player.session.source.Id, 'Second')
  assert.equal(app.player.session.subtitle.Index, 3)
  await assert.rejects(makeSession(movie('movie'), { source: 'Removed' }), /no longer available/)
})

test('two subtitle tracks render and move independently, then clear when the first is turned off or takes the second track', async (t) => {
  const { begin, plane } = tv(t), player = await begin({ subtitle: 2 })
  choose('Subtitles')
  choose('Second subtitles')
  assert.deepEqual(labels(), ['Off', 'French', 'Italian'])
  choose('French')
  await until(() => player.second.lines)
  plane.at = 9950
  player.tick()
  assert.deepEqual([words(player.words), words(player.otherWords)], ['Hello', 'Bonjour'])
  choose('Second timing')
  choose('Earlier')
  player.tick()
  assert.deepEqual([words(player.words), words(player.otherWords)], ['Hello', ''])
  player.key('back')
  assert.equal(labels()[player.options.at], 'Second timing')
  player.key('back')
  choose('Timing')
  choose('Later')
  assert.equal(player.subtitles.delay, 0.1)
  assert.equal(player.second.delay, -0.1)
  player.key('back')
  choose('French')
  assert.equal(player.secondTrack, null)
  choose('Second subtitles')
  choose('Italian')
  player.key('back')
  choose('Off')
  assert.equal(player.secondTrack, null)
  assert.equal(player.second.turn, null)
})

test('subtitle providers follow account rights and download the selected result using its whole provider ID', async (t) => {
  const { begin, calls } = tv(t), player = await begin()
  choose('Subtitles')
  choose('Find subtitles')
  choose('Spanish')
  await until(() => labels()[0].includes('Exact match'))
  choose('Spanish subtitles · Exact match')
  await until(() => player.session.subtitle && player.session.subtitle.Index === 7)
  assert.deepEqual(calls.slice(-2), ['/Items/movie/RemoteSearch/Subtitles/spa', '/Items/movie/RemoteSearch/Subtitles/Test%20%2F%201'])
  assert.equal(player.choice, 'Subtitles')
})

test('accounts without subtitle management only see existing tracks', async (t) => {
  const { begin } = tv(t, false)
  await begin()
  choose('Subtitles')
  assert.ok(!labels().includes('Find subtitles'))
})

test('a sleep timer follows a queue, pauses it when due and overrides repeat at the end of a title', async (t) => {
  const { begin, movie, plane, playing } = tv(t)
  await begin({ queue: [movie('second')] })
  choose('Sleep timer')
  choose('15 min')
  const untilThen = app.player.sleepTimer.at
  app.player.key('back')
  choose('Repeat')
  choose('Everything')
  plane.on.onstreamcompleted()
  await playing('second')
  assert.equal(app.player.sleepTimer.at, untilThen)
  plane.on.onstreamcompleted()
  await playing('movie')
  app.player.sleepTimer.at = Date.now() - 1
  app.player.tick()
  assert.equal(plane.state, 'PAUSED')
  assert.equal(app.player.sleepTimer, null)
  app.player.key('down')
  choose('Sleep timer')
  choose('End of this')
  app.player.toggle(true)
  plane.on.onstreamcompleted()
  assert.equal(app.player, null)
})

test('jumping in a queue preserves both earlier and later items, including duplicate IDs', async (t) => {
  const { begin, movie, playing } = tv(t)
  await begin({ queue: [movie('second'), movie('movie')] })
  choose('Queue')
  choose('second')
  await playing('second')
  assert.deepEqual(app.player.playlist.map((x) => x.Id), ['movie', 'second', 'movie'])
  app.player.previous()
  await playing('movie')
  assert.deepEqual(app.player.queue.map((x) => x.Id), ['second', 'movie'])
})

test('offline videos use the local element even on Android and Samsung, report progress locally and release their URL exactly once', async (t) => {
  const { movie, requests, reports, calls } = tv(t)
  globalThis.BloomTV = { open() { throw new Error('must not open the native player') } }
  const offline = { url: 'blob:movie', onProgress: (...args) => calls.push(args), release: () => calls.push('released') }
  play(movie('movie'), { local: true, offline, from: 60 })
  const player = app.player, video = player.engine.video
  assert.equal(video.src, 'blob:movie')
  Object.assign(video, { paused: true, readyState: 4, playbackRate: 1, play() { this.paused = false } })
  video.onloadedmetadata()
  video.oncanplay()
  video.onplaying()
  assert.equal(video.currentTime, 60)
  assert.ok(!labels().includes('Quality'))
  assert.ok(player.setSpeed(1.5))
  assert.equal(video.playbackRate, 1.5)
  player.rateCheck = { start: Date.now() - 4000, from: 56 }
  player.tick()
  assert.equal(video.playbackRate, 1)
  assert.ok(!labels().includes('Speed'))
  video.currentTime = 123
  player.tell()
  video.onended()
  player.leave()
  assert.deepEqual(calls.slice(-3), [[123], [1000, true], 'released'])
  assert.deepEqual([reports, requests], [[], []])
})

test('picks for the same user and item ID on another server are independent', (t) => {
  const { movie } = tv(t), item = movie('movie')
  pick(item, { isOff: true })
  assert.equal(pickedFor(item).isOff, true)
  app.account.server = 'another'
  assert.deepEqual(pickedFor(item), {})
})

test('the TV remembers successful manual speeds per account only when enabled', async (t) => {
  const { begin, movie, playing } = tv(t)
  const previous = prefs.rememberSpeed
  t.after(() => { prefs.rememberSpeed = previous })
  prefs.rememberSpeed = true
  await begin()
  choose('Speed')
  choose('2×')
  play(movie('two'))
  await playing('two')
  assert.equal(app.player.speed, 2)
  prefs.rememberSpeed = false
  play(movie('three'))
  await playing('three')
  assert.equal(app.player.speed, 1)
  prefs.rememberSpeed = true
  app.account.server = 'other'
  play(movie('four'))
  await playing('four')
  assert.equal(app.player.speed, 1)
})

test('Android subtitle files are private to this playback and survive track changes without sending an invalid index', async (t) => {
  const { begin, reports } = tv(t)
  let request
  globalThis.BloomTV = { chooseSubtitle: (id) => { request = id } }
  const player = await begin()
  choose('Subtitles')
  choose('Open a subtitle file')
  globalThis.bloomShell(0, { name: 'subtitle', request, text: 'WEBVTT\n\n00:00.000 --> 00:04.000 align:start\n<i>Hello</i>' })
  player.tick()
  assert.equal(words(player.words), 'Hello')
  assert.equal(reports.at(-1).SubtitleStreamIndex, -1)
  choose('French')
  choose('Second subtitles')
  choose('Subtitle file')
  player.tick()
  assert.equal(words(player.otherWords), 'Hello')
  player.key('back')
  choose('Open a subtitle file')
  player.leave()
  globalThis.bloomShell(0, { name: 'subtitle', request, text: '00:00.000 --> 00:01.000\nIgnoring' })
  assert.equal(player.second.lines, null)
})

test('SRT, WebVTT, ASS and SSA files provide only valid ordered text cues', async () => {
  const { subtitleFile } = await import('../src/subtitles.js')
  const cue = { start: 1.5, end: 3.75, words: 'Hello, there' }
  assert.deepEqual(subtitleFile('1\r\n00:00:01,500 --> 00:00:03,750\r\nHello, there\r\n'), [cue])
  assert.deepEqual(subtitleFile('WEBVTT\n\n00:01.500 --> 00:03.750 align:start\nHello, there'), [cue])
  for (const layer of ['0', 'Marked=1']) {
    assert.deepEqual(subtitleFile('[Events]\nDialogue: ' + layer + ',0:00:01.50,0:00:03.75,Default,,0,0,0,,{\\an8}Hello, there'), [cue])
  }
  assert.deepEqual(subtitleFile('Invalid\n\n00:30.000 --> 00:10.000\nReverse'), [])
})

test('Android audio timing changes in 50 ms steps and resets to the original clock', async (t) => {
  const { movie, calls } = tv(t)
  let id
  delete globalThis.webapis
  globalThis.BloomTV = {
    open: (n) => { id = n }, close() {}, play() {}, position: () => 7000,
    audioDelay: (n, seconds) => calls.push([n, seconds]),
  }
  play(movie('movie'))
  await until(() => id)
  globalThis.bloomShell(id, { serial: 0, name: 'ready' })
  globalThis.bloomShell(id, { serial: 0, name: 'playing' })
  app.player.show('options')
  choose('Audio timing')
  choose('Earlier')
  choose('Reset')
  choose('Later')
  assert.deepEqual(calls, [[id, -0.05], [id, 0], [id, 0.05]])
})

test('About, playback information and chapter images follow the current selection and clear on Back', async (t) => {
  const { begin } = tv(t), detail = app.client.item
  app.client.item = async (id) => ({
    ...await detail(id), Overview: 'A trip to the coast.', People: [{ Name: 'Jo' }],
    Chapters: [{ Name: 'Home', StartPositionTicks: 0, ImageTag: 'start' }, { Name: 'The sea', StartPositionTicks: 60e7, ImageTag: 'end' }],
  })
  const player = await begin()
  choose('About')
  assert.equal(words(player.info), 'A trip to the coast.')
  player.key('right')
  assert.equal(words(player.info), 'Jo')
  player.key('back')
  assert.equal(words(player.info), '')
  choose('Playback info')
  assert.match(words(player.info), /Direct play · mp4 · 1920 × 1080/)
  player.key('back')
  choose('Chapters')
  assert.match(player.peek.firstChild.style.cssText, /Images\/Chapter\/0/)
  player.key('right')
  assert.match(player.peek.firstChild.style.cssText, /Images\/Chapter\/1/)
  player.key('ok')
  assert.equal(player.now, 60)
  player.key('back')
  assert.ok(!player.peek.classList.contains('on'))
})

test('changing versions while paused keeps the same position and waits for Play', async (t) => {
  const { begin, plane } = tv(t), player = await begin()
  plane.at = 123500
  player.toggle(false)
  choose('Version')
  choose('Second · 1080p · H264')
  await until(() => !player.isOpening && player.session.source.Id === 'Second')
  assert.equal(player.now, 123.5)
  assert.ok(player.isPaused)
  assert.equal(plane.state, 'READY')
  player.toggle(true)
  assert.equal(plane.state, 'PLAYING')
})

test('a saved video cannot replace a SyncPlay session or launch on another device', (t) => {
  const { movie, calls } = tv(t)
  app.sync = { isActive: true, offer() { calls.push('offered') } }
  app.devices = { target: {}, send() { calls.push('sent') } }
  play(movie('movie'), { offline: { url: 'blob:test', release() { calls.push('released') } } })
  assert.deepEqual(calls, ['released'])
  assert.equal(app.player, null)
})

test('a direct request follows the selected device while remote commands remain local', async (t) => {
  const { movie, calls, playing } = tv(t)
  app.devices = { target: {}, send(item, options) { calls.push([item.Id, options.from]) } }
  play(movie('movie'), { from: 123 })
  assert.deepEqual(calls, [['movie', 123]])
  play(movie('movie'), { local: true })
  await playing('movie')
})
