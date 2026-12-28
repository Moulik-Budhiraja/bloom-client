// What the settings do while something plays.
import test from 'node:test'
import assert from 'node:assert/strict'
import { FakePlane, wait } from './setup.mjs'
const { app, start, top, useAccount } = await import('../src/app.js')
const player = await import('../src/player.js')
const { hear } = await import('../src/remote.js')
const { refreshPreferences, setLocal, setPref } = await import('../src/preferences.js')
const { chooseTracks, deviceProfile, pick, picked, startOf } = await import('../src/session.js')
const { subtitlePlace, subtitleStyle } = await import('../src/look.js')
const { playTheme } = await import('../src/theme.js')
const { Page } = await import('../src/ui.js')

const abilities = { containers: 'mkv', video: 'h264,hevc', audio: 'aac,ac3', width: 3840, streamAudio: 'aac' }
const until = async (is, what) => { for (let i = 0; i < 400 && !is(); i++) await wait(5); assert.ok(is(), what) }
const words = (el) => (el.words || '') + el.children.map(words).join('')
const episodes = [1, 2, 3, 4, 5, 6, 7].map((n) => ({ Id: `e${n}`, Name: `Episode ${n}`, Type: 'Episode', SeriesId: 'show', SeriesName: 'Show', ParentIndexNumber: 1, IndexNumber: n, RunTimeTicks: 1000e7 }))
const movie = { Id: 'film', Name: 'Film', Type: 'Movie', RunTimeTicks: 1000e7 }, trailers = ['t1', 't2'].map((Id) => ({ Id, Name: Id, Type: 'Trailer', RunTimeTicks: 1000e7 }))
const STREAMS = [{ Type: 'Video', Index: 0, VideoRangeType: 'SDR' }, { Type: 'Audio', Index: 1, Language: 'eng', Codec: 'aac', IsDefault: true }, { Type: 'Audio', Index: 2, Language: 'jpn', Codec: 'aac' }, { Type: 'Subtitle', Index: 3, Language: 'eng', Codec: 'subrip', IsExternal: true }, { Type: 'Subtitle', Index: 4, Language: 'fre', Codec: 'subrip', IsExternal: true }]
let users = 0
/** A TV with a server that plays whatever is asked for. Every title is 1000 seconds long, and `at` says how far it is. */
async function begin(t, { segments = [], settings = {}, intros = [], configuration = {} } = {}) {
  const account = { base: 'http://server', user: `watching${++users}`, token: 't', version: '12.1.0', userName: 'Someone' }, plane = new FakePlane(), asked = []
  plane.getDuration = () => 1000000
  plane.tracks = [1, 2].map((index) => ({ type: 'AUDIO', index }))
  plane.sound = 1
  globalThis.webapis = { avplay: plane }
  globalThis.fetch = async (url, { body } = {}) => {
    const path = url.replace(account.base, ''), sent = body && JSON.parse(body), one = (id) => episodes.concat(movie, trailers).find((x) => x.Id === id)
    asked.push({ path, sent })
    const found = (/Stream\.js/.test(path) && { TrackEvents: [{ StartPositionTicks: 0, EndPositionTicks: 1e10, Text: 'Words' }] }) || (/PlaybackInfo/.test(path) && {
      PlaySessionId: 'x', MediaSources: [{ Id: 'a', Container: 'mkv', Protocol: 'File', SupportsDirectPlay: sent.EnableDirectPlay && !(sent.MaxStreamingBitrate < 5000000) && !STREAMS.some((x) => x.Channels > sent.MaxAudioChannels && x.Index === sent.AudioStreamIndex), TranscodingUrl: '/converted.m3u8', DefaultAudioStreamIndex: 1, DefaultSubtitleStreamIndex: -1, MediaStreams: STREAMS }],
    }) || (/MediaSegments/.test(path) && { Items: segments.map(([Type, from, to]) => ({ Type, StartTicks: from * 1e7, EndTicks: to * 1e7 })) })
      || (/\/Intros/.test(path) && { Items: intros }) || (/Episodes/.test(path) && { Items: episodes }) || (/Endpoint/.test(path) && { IsInNetwork: true }) || (/Users\/Me/.test(path) && { Configuration: configuration })
      || (/^\/Items\/\w+\?/.test(path) && { ...one(/^\/Items\/(\w+)/.exec(path)[1]), MediaSources: [{ Id: 'a', DefaultAudioStreamIndex: 1, DefaultSubtitleStreamIndex: -1, MediaStreams: STREAMS }] }) || { Items: [] }
    return { ok: true, text: async () => JSON.stringify(found) }
  }
  // The player writes down how far each one was watched.
  for (const x of episodes.concat(movie, trailers)) delete x.UserData
  useAccount(account)
  await refreshPreferences()
  for (const name of Object.keys(settings)) setPref(name, settings[name])
  start(new Page())
  const it = {
    asked, plane,
    async play(item, options) { player.play(item, options); await it.on(item) },
    /** Waits until a title plays and it's known what comes after it. */
    async on(item) { await until(() => app.player && app.player.item.Id === item.Id && plane.state === 'PLAYING' && app.player.before !== undefined && (item.Type !== 'Episode' || app.player.after), `${item.Id} plays`) },
    at(seconds) { plane.at = seconds * 1000; app.player.tick() },
    async ends() { const { on } = plane; on.onstreamcompleted(); await wait(20) },
    prompt: () => (app.player.asked ? app.player.promptButtons.list.map((x) => words(x.el)).join() : null),
  }
  t.after(async () => { if (app.player) app.player.leave(); player.drop(true); await wait(10); start(new Page()); useAccount(null); delete globalThis.webapis; picked.of = null })
  return it
}

test('each kind of part is skipped, offered or left alone by its own setting', async (t) => {
  const tv = await begin(t, { segments: [['Recap', 0, 20], ['Intro', 30, 60], ['Commercial', 100, 130], ['Preview', 200, 230]], settings: { 'segmentActions.Intro': 'skip', 'segmentActions.Commercial': 'ignore' } })
  await tv.play(episodes[0])
  tv.at(5)
  assert.equal(tv.prompt(), 'Skip recap')
  app.player.key('ok')
  await wait(20)
  assert.equal(tv.plane.at, 20000)
  tv.at(31)
  await wait(20)
  assert.equal(tv.plane.at, 60000)
  // A player that lands a little before the end doesn't go round in circles, and someone who goes back wants to see it.
  tv.plane.calls.length = 0
  tv.at(57)
  assert.deepEqual([tv.plane.calls, tv.prompt()], [[], null])
  tv.at(110)
  assert.deepEqual([tv.plane.calls, tv.prompt()], [[], null])
  tv.at(210)
  assert.equal(tv.prompt(), 'Skip preview')
  // Back leaves it be.
  app.player.key('back')
  assert.equal(tv.prompt(), null)
  tv.at(211)
  assert.equal(tv.prompt(), null)
})

test('credits lead to the next episode, or to what’s after them', async (t) => {
  const tv = await begin(t, { segments: [['Outro', 900, 1000]] })
  await tv.play(episodes[0])
  tv.at(910)
  assert.equal(tv.prompt(), 'Watch credits,Play')
  app.player.key('left'); app.player.key('ok')
  tv.at(911)
  assert.equal(tv.prompt(), null, 'they aren’t offered to be skipped then')
  // Without the next one there's only the end of the credits to go to.
  setPref('playNext', false)
  await tv.play(episodes[1])
  tv.at(910)
  assert.equal(tv.prompt(), 'Skip credits')
  app.player.key('ok')
  await tv.on(episodes[2])
  setPref('playNext', true)
  setPref('segmentActions.Outro', 'skip')
  tv.at(910)
  await tv.on(episodes[3])
  setPref('segmentActions.Outro', 'ignore')
  tv.at(910)
  assert.equal(tv.prompt(), 'Watch credits,Play')
})

test('credits with more after them end where they end', async (t) => {
  const tv = await begin(t, { segments: [['Outro', 900, 950]], settings: { 'segmentActions.Outro': 'skip' } })
  await tv.play(episodes[0])
  tv.at(901)
  await wait(20)
  assert.deepEqual([tv.plane.at, app.player.item.Id], [950000, 'e1'])
})

test('after some episodes that came by themselves it asks whether anyone is there', async (t) => {
  const tv = await begin(t, { settings: { stillWatchingAfter: 2 } })
  await tv.play(episodes[0])
  await tv.ends()
  await tv.on(episodes[1])
  await tv.ends()
  assert.equal(app.player, null)
  const page = top()
  assert.match(words(page.el), /Still watching\?/)
  assert.deepEqual(page.line.list.map((x) => words(x.el)), ['Keep watching', 'Stop'])
  page.key('ok')
  await tv.on(episodes[2])
  await tv.ends()
  await tv.on(episodes[3])
  // Someone who presses a button is there.
  app.player.key('up')
  await tv.ends()
  await tv.on(episodes[4])
  setPref('stillWatchingAfter', 0)
  await tv.ends()
  await tv.on(episodes[5])
})

test('an episode is the last one when the next isn’t wanted', async (t) => {
  const tv = await begin(t, { settings: { playNext: false } })
  await tv.play(episodes[0])
  tv.at(980)
  assert.equal(tv.prompt(), null)
  await tv.ends()
  assert.equal(app.player, null)
})

test('episodes sent from another device go by the same settings, and what’s added waits for the trailers', async (t) => {
  const tv = await begin(t, { settings: { stillWatchingAfter: 2 }, intros: trailers })
  // In an order of their own, as when they were shuffled.
  await tv.play(episodes[4], { from: 100, queue: [episodes[1], episodes[3]] })
  await tv.ends()
  await tv.on(episodes[1])
  await tv.ends()
  assert.equal(app.player, null)
  assert.match(words(top().el), /Still watching/)
  top().key('ok')
  await tv.on(episodes[3])
  setPref('playNext', false)
  app.player.enqueue([episodes[0]], true)
  await tv.ends()
  assert.equal(app.player, null)
  setPref('cinemaMode', true)
  player.play(movie)
  await tv.on(trailers[0])
  app.player.enqueue([episodes[0]], true)
  assert.deepEqual(app.player.queue.map((x) => x.Id), ['t2', 'film', 'e1'])
})
test('what another device asks for doesn’t bring up the controls, and leaves them there when they are', async (t) => {
  const tv = await begin(t), ask = async (Command, more) => { hear({ type: 'Playstate', data: { Command, ...more } }); await wait(30) }
  await tv.play(episodes[1])
  tv.at(100)
  await ask('Pause')
  assert.deepEqual([app.player.isPaused, !!app.player.isShown], [true, false])
  await ask('Seek', { SeekPositionTicks: 300e7 })
  assert.deepEqual([tv.plane.at, !!app.player.isShown], [300000, false])
  await ask('FastForward')
  await ask('Rewind')
  await ask('Unpause')
  await ask('PlayPause')
  assert.deepEqual([app.player.isPaused, !!app.player.isShown], [true, false])
  await ask('NextTrack')
  await tv.on(episodes[2])
  assert.ok(!app.player.isShown)
  // The TV's own remote still does.
  app.player.key('pause')
  assert.ok(app.player.isShown)
  await ask('Seek', { SeekPositionTicks: 200e7 })
  assert.ok(app.player.isShown)
})
test('Left and Right skip as far as they’re told, and the controls go when they’re told', async (t) => {
  const tv = await begin(t, { settings: { skipBack: 30, skipForward: 15, controlsSeconds: 2 } }), now = t.mock.method(Date, 'now')
  await tv.play(movie, { from: 100 })
  tv.at(100)
  app.player.key('right')
  assert.equal(app.player.aim, 115)
  app.player.key('left')
  assert.equal(app.player.aim, 85)
  // Holding goes on in bigger steps.
  app.player.key('right', 7)
  assert.equal(app.player.aim, 115)
  app.player.land()
  await wait(20)
  const from = Date.now()
  for (const [ms, isShown] of [[1900, true], [2100, false]]) {
    now.mock.mockImplementation(() => from + ms)
    app.player.usedAt = from
    app.player.tick()
    assert.equal(app.player.isShown, isShown)
  }
})

test('the time says what’s left, or where it is and how long all of it is', async (t) => {
  const tv = await begin(t)
  await tv.play(movie)
  app.player.show('time')
  tv.at(100)
  assert.deepEqual([app.player.rest.words, app.player.bar.style.width], ['-15:00', '1514px'])
  setPref('showsRemainingTime', false)
  assert.equal(app.player.rest.words, '1:40 / 16:40')
  assert.ok(parseInt(app.player.bar.style.width, 10) < 1514)
})

test('it goes on a little before the place it was left at', async (t) => {
  await begin(t, { settings: { resumeRewind: 10 } })
  const at = (seconds) => startOf({ RunTimeTicks: 1000e7, UserData: { PlaybackPositionTicks: seconds * 1e7 } })
  assert.deepEqual([at(100), at(4), at(0), at(990)], [90, 0, 0, 0])
})

test('trailers come before a film from its start, and can be left out one by one or all of them can fail', async (t) => {
  const tv = await begin(t, { intros: trailers, settings: { cinemaMode: true, stillWatchingAfter: 2 } })
  const buttons = () => app.player.options.list.map((x) => words(x.el))
  player.play(movie)
  await tv.on(trailers[0])
  await until(() => buttons().includes('Next trailer'))
  tv.at(980)
  assert.equal(tv.prompt(), null)
  await tv.ends()
  await tv.on(trailers[1])
  await until(() => buttons().includes('Skip to the movie'))
  tv.plane.on.onerror('PLAYER_ERROR_CONNECTION_FAILED')
  await until(() => app.player.session && app.player.session.tries === 1)
  tv.plane.on.onerror('PLAYER_ERROR_CONNECTION_FAILED')
  await until(() => app.player.session && app.player.session.tries === 2)
  tv.plane.on.onerror('PLAYER_ERROR_CONNECTION_FAILED')
  await tv.on(movie)
  assert.equal(app.player.trailers, 0)
  // Not for one that's carried on with, or for an episode.
  await tv.play(movie, { from: 300 })
  await tv.play({ ...movie, UserData: { PlaybackPositionTicks: 300e7 } })
  await tv.play(episodes[0])
})

test('the server is told how large, how bright and with how many channels it may be', async (t) => {
  await begin(t)
  const how = (settings) => { const { TranscodingProfiles: [stream], CodecProfiles } = deviceProfile(abilities, 1e9, { hdr: 'automatic', maxHeight: 0, audioChannels: 0, ...settings }), find = (name) => CodecProfiles.flatMap((x) => x.Conditions.filter((y) => y.Property === name).map((y) => y.Value)).join(); return [find('Width'), find('VideoRangeType'), find('AudioChannels'), stream.MaxAudioChannels] }
  assert.deepEqual(how({}), ['3840', '', '', '6'])
  assert.deepEqual(how({ maxHeight: 2160 }), ['3840', '', '', '6'])
  assert.deepEqual(how({ maxHeight: 1080 })[0], '1920')
  assert.deepEqual(how({ maxHeight: 720 })[0], '1280')
  assert.match(how({ hdr: 'off' })[1], /^SDR\|/)
  assert.deepEqual(how({ audioChannels: 2 }).slice(2), ['2', '2'])
  assert.deepEqual(how({ audioChannels: 6 }).slice(2), ['6', '6'])
})

test('a sound the server didn’t look at is asked about by its number', async (t) => {
  const tv = await begin(t, { settings: { audioChannels: 2 } }), asked = () => tv.asked.filter((x) => /PlaybackInfo/.test(x.path)).map((x) => x.sent.AudioStreamIndex)
  await tv.play(movie)
  assert.deepEqual(asked(), [undefined])
  STREAMS[1].Channels = 6
  t.after(() => { delete STREAMS[1].Channels })
  await tv.play(episodes[0])
  assert.deepEqual([asked(), app.player.session.isDirect], [[undefined, undefined, 1], false])
})

test('it streams at the rate that’s set, and the player can choose another for now', async (t) => {
  const tv = await begin(t, { settings: { homeBitrate: 3000000, awayBitrate: 1500000 } }), rate = () => tv.asked.filter((x) => /PlaybackInfo/.test(x.path)).at(-1).sent.MaxStreamingBitrate
  await tv.play(movie)
  assert.equal(rate(), 3000000)
  app.player.openChoice('Quality')
  const list = app.player.options.list
  assert.deepEqual([list.map((x) => words(x.el)), list.filter((x) => x.isOn()).map((x) => words(x.el))], [['Original', '40 Mbps', '20 Mbps', '10 Mbps', '5 Mbps', '3 Mbps', '2 Mbps'], ['3 Mbps']])
  list[1].run()
  await until(() => app.player.session.isDirect && tv.plane.state === 'PLAYING')
  assert.equal(rate(), 40000000)
})

test('subtitles are put into the picture when the server converts it, for those who want that', async (t) => {
  const tv = await begin(t, { settings: { homeBitrate: 3000000, burnInSubtitles: true } }), last = () => tv.asked.filter((x) => /PlaybackInfo/.test(x.path)).at(-1).sent
  await tv.play(movie)
  assert.equal(app.player.session.isBurnedIn, false, 'there are none')
  app.player.pickSubtitle(app.player.session.subtitles[0])
  await until(() => app.player.session.isBurnedIn && tv.plane.state === 'PLAYING')
  assert.deepEqual([last().SubtitleStreamIndex, last().DeviceProfile.SubtitleProfiles, last().AlwaysBurnInSubtitleWhenTranscoding], [3, [], true])
  setPref('homeBitrate', 0)
  await tv.play(episodes[0])
  app.player.pickSubtitle(app.player.session.subtitles[0])
  await wait(20)
  tv.at(10)
  assert.deepEqual([app.player.session.isDirect, app.player.session.isBurnedIn, app.player.subtitles.words], [true, false, 'Words'], 'the file itself needs none of that')
})

test('tracks go by the account, or by this TV where it has its own', async (t) => {
  await begin(t)
  const sounds = STREAMS.filter((x) => x.Type === 'Audio'), lines = STREAMS.filter((x) => x.Type === 'Subtitle'), itself = { DefaultAudioStreamIndex: 1, DefaultSubtitleStreamIndex: 4 }
  const now = (item = movie) => { const { audio, subtitle } = chooseTracks(item, itself, sounds, lines, 'aac', {}); return [audio.Index, subtitle && subtitle.Index] }
  // The server has gone by them already.
  assert.deepEqual(now(), [1, 4])
  setPref('AudioLanguagePreference', 'jpn')
  setPref('SubtitleMode', 'None')
  assert.deepEqual(now(), [1, 4])
  for (const name of ['AudioLanguagePreference', 'SubtitleMode']) setLocal(name, true)
  assert.deepEqual(now(), [1, null], 'the file’s own default comes first')
  setLocal('PlayDefaultAudioTrack', true)
  setPref('PlayDefaultAudioTrack', false)
  assert.deepEqual(now(), [2, null])
  setPref('SubtitleMode', 'Always')
  setLocal('SubtitleLanguagePreference', true)
  setPref('SubtitleLanguagePreference', 'fre')
  assert.deepEqual(now(), [2, 4])
  setPref('SubtitleMode', 'Smart')
  setPref('SubtitleLanguagePreference', 'eng')
  assert.deepEqual(now(), [2, 3])
  // What was picked for a show is also for its next episode, and later on for the same one only if it's remembered.
  pick(episodes[0], { audio: sounds[0] })
  pick(episodes[0], { subtitle: null, isOff: true })
  assert.deepEqual([now(episodes[1]), now(movie)], [[1, null], [2, 3]])
  picked.of = null
  assert.deepEqual([now(episodes[0]), now(episodes[1])], [[1, null], [2, 3]])
  setLocal('RememberAudioSelections', true)
  setPref('RememberAudioSelections', false)
  assert.deepEqual(now(episodes[0]), [2, null])
})

test('subtitles look the way they’re set, also while they’re on', async (t) => {
  const tv = await begin(t)
  await tv.play(movie)
  const style = () => app.player.words.style.cssText
  assert.match(style(), /font-size:47\.52px;.*font-weight:500;color:rgba\(255,255,255,1\);text-shadow:0 0/)
  assert.equal(app.player.subs.style.bottom, '70px')
  for (const [name, value] of Object.entries({ subtitleSize: 150, subtitleFont: 'Georgia', subtitleColor: '#FFE34D', subtitleBold: true, subtitleOutline: false, subtitleOpacity: 50, subtitleBackground: 40, subtitlePosition: 20 })) setPref(name, value)
  assert.match(style(), /font-family:Georgia,Gelasio,serif;font-size:71\.28px;.*font-weight:700;color:rgba\(255,227,77,0\.5\);text-shadow:none;.*background:rgba\(0,0,0,0\.4\)/)
  assert.equal(app.player.subs.style.bottom, `${subtitlePlace()}px`)
  assert.equal(subtitlePlace(), 200)
  assert.match(subtitleStyle(540), /font-size:35\.64px/)
})

test('a title’s music plays while its page is open, and stops at once for a video', async (t) => {
  const tv = await begin(t), sounds = []
  globalThis.Audio = class { constructor(url) { this.url = url; this.volume = 1; sounds.push(this) } play() { this.isOn = true; return Promise.resolve() } pause() { this.isOn = false } load() {} removeAttribute() {} }
  t.after(() => { delete globalThis.Audio })
  await playTheme('a', async () => 'song a')
  assert.equal(sounds.length, 0)
  setPref('showBackdropMusic', true)
  setPref('backdropMusicVolume', 20)
  await playTheme('a', async () => 'song a')
  await playTheme('a', async () => 'song a')
  assert.deepEqual([sounds.length, sounds[0].url, sounds[0].isOn], [1, 'song a', true])
  await until(() => sounds[0].volume === 0.2, 'as loud as it should be')
  await playTheme('b', async () => 'song b')
  await until(() => !sounds[0].isOn, 'the last one fades out')
  assert.equal(sounds[1].isOn, true)
  player.play(movie)
  assert.equal(sounds[1].isOn, false)
  await tv.on(movie)
})
