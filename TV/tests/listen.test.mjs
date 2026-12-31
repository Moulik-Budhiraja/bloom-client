import test from 'node:test'
import assert from 'node:assert/strict'
import { wait } from './setup.mjs'

const { app, start, close, top } = await import('../src/app.js')
const { TICKS, Client } = await import('../src/api.js')
const { useClient } = await import('../src/art.js')
const { Buttons, button, Page } = await import('../src/ui.js')
const { prefs } = await import('../src/preferences.js')
const { listen, addToPlaylist, audioCard, watchListening } = await import('../src/listen.js')

const track = (Id, Type = 'Audio') => ({ Id, Type, Name: Id, MediaType: 'Audio', Artists: ['Ada'], RunTimeTicks: 300 * TICKS })
const words = (el) => el.words || el.children.map(words).join('')
const press = (line, label) => {
  const choice = line.list.find((x) => words(x.el) === label)
  assert.ok(choice, `Couldn't find ${label} among ${line.list.map((x) => words(x.el)).join(', ')}`)
  choice.run()
}
function setup(t) {
  const calls = [], server = new Client({ base: 'http://server', user: 'A', version: '10.11.0', token: 'secret' })
  const songs = [track('A'), track('B'), track('C')]
  app.client = server
  app.account = { user: server.user }
  useClient(server)
  start(new Page())
  server.item = async (id) => songs.find((x) => x.Id === id) || track(id)
  server.send = async (method, path, query, body) => {
    calls.push({ method, path, query, body })
    if (path.endsWith('/PlaybackInfo')) {
      const Id = path.split('/')[2]
      return { PlaySessionId: 'abc', MediaSources: [{ Id, Container: 'mp3', SupportsDirectPlay: body.EnableDirectPlay, TranscodingUrl: '/Audio/' + Id + '/stream.mp3?StartTimeTicks=' + body.StartTimeTicks }] }
    }
    if (path.endsWith('/Lyrics')) return { Lyrics: [{ Start: 0, Text: 'First' }, { Start: 8 * TICKS, Text: 'Second' }] }
    if (path === '/Items') return { Items: songs }
    if (path === '/Playlists/one/Items' && method === 'GET') return { Items: [songs[0], songs[1], songs[0]].map((x, i) => ({ ...x, PlaylistItemId: 'row' + i })) }
  }
  globalThis.Audio = class {
    currentTime = 0
    play() { if (!this.loaded) this.load(); this.onplaying(); return Promise.resolve() }
    pause() { this.paused = true }
    removeAttribute() { this.src = null }
    load() { if (this.src) { this.loaded = true; this.onloadedmetadata() } }
  }
  t.after(() => {
    if (app.listener) app.listener.leave()
    start(new Page())
    app.client = null
    app.devices = null
    useClient(null)
    delete globalThis.Audio
    prefs.musicBitrate = 0
  })
  return { server, calls, songs }
}

test('a playing queue follows the TV back to browsing, the TV reports listening and releases the decoder at the end', async (t) => {
  const { calls, songs } = setup(t)
  const bar = new Buttons([button('Home'), { ...button('Search'), key: 'search' }])
  bar.whole = bar.list
  const release = watchListening(bar)
  const player = listen(songs[0], { queue: songs.slice(1) })
  await wait(5)
  assert.equal(app.listener, player)
  assert.equal(player.isOpening, false)
  assert.match(player.audio.src, /^http:\/\/server\/Audio\/A\/stream.mp3\?static=true/)
  const sound = player.audio
  close()
  assert.equal(app.listener, player)
  press(bar, 'Now playing')
  assert.equal(top().row.items.length, 3)
  player.key('pause')
  assert.equal(player.isPaused, true)
  player.key('playpause')
  player.key('forward')
  assert.equal(sound.currentTime, prefs.skipForward)
  sound.onended()
  await wait(5)
  assert.equal(player.item.Id, 'B')
  assert.equal(sound.src, null)
  player.next()
  await wait(5)
  assert.equal(player.item.Id, 'C')
  player.audio.onended()
  assert.equal(app.listener, null)
  assert.equal(bar.list.length, 2)
  assert.equal(app.pages.length, 1)
  assert.deepEqual(calls.filter((x) => x.path === '/Sessions/Playing/Stopped').map((x) => x.body.ItemId), ['A', 'B', 'C'])
  release()
})

test('an audiobook resumes, seeks by chapter and reopens converted audio at the right offset when needed', async (t) => {
  const { server, calls } = setup(t)
  const book = { ...track('Book', 'AudioBook'), UserData: { PlaybackPositionTicks: 100 * TICKS }, Chapters: [{ StartPositionTicks: 0 }, { Name: 'Second', StartPositionTicks: 150 * TICKS }] }
  server.item = async () => book
  prefs.musicBitrate = 192000
  const player = listen(book)
  await wait(5)
  assert.equal(player.now, 100)
  assert.equal(calls.find((x) => x.path.endsWith('/PlaybackInfo')).body.MaxStreamingBitrate, 192000)
  press(top().options, 'Chapters')
  top().key('down')
  top().key('ok')
  assert.equal(player.now, 150)
  const before = player.audio
  before.onerror()
  await wait(5)
  assert.equal(player.now, 150)
  assert.equal(player.session.method, 'Transcode')
  player.toggle(false)
  player.seek(210)
  await wait(5)
  assert.equal(player.now, 210)
  assert.equal(player.isPaused, true)
  assert.match(player.audio.src, /StartTimeTicks=2100000000/)
  player.toggle(true)
  player.audio.currentTime = 10
  player.leave()
  assert.equal(calls.filter((x) => x.path === '/Sessions/Playing/Stopped').pop().body.PositionTicks, 220 * TICKS)
  assert.ok(calls.some((x) => x.path === '/Videos/ActiveEncodings'))
})

test('an album starts at the selected song and repeated queue entries keep their own positions', async (t) => {
  const { songs, calls, server } = setup(t)
  const album = { Id: 'Album', Name: 'Album', Type: 'MusicAlbum' }
  server.item = async (id) => id === album.Id ? album : songs.find((x) => x.Id === id)
  listen(album)
  await wait(5)
  assert.equal(calls.find((x) => x.path === '/Items').query.sortBy, 'ParentIndexNumber,IndexNumber,SortName')
  const page = top()
  page.songs.open(page.songs.items[1])
  await wait(5)
  const player = app.listener
  assert.equal(player.at, 1)
  player.enqueue([songs[0]], true)
  const original = player.queue.slice()
  player.shuffle()
  assert.equal(player.queue[0], original[1])
  player.shuffle()
  assert.deepEqual(player.queue, original)
  player.remove(original[0])
  assert.equal(player.at, 0)
  assert.equal(player.queue[1], original[2])
  player.repeat = 2
  player.audio.onended()
  await wait(5)
  assert.equal(player.item.Id, 'B')
  press(top().options, 'Lyrics')
  top().key('down')
  top().key('ok')
  assert.equal(player.now, 8)
  close()
  player.speed(1.5)
  assert.equal(player.audio.playbackRate, 1.5)
  player.sleep(-1)
  player.audio.onended()
  assert.equal(player.isPaused, true)
})

test('playlist edits use entry identities, and a title can be added to a matching playlist or a new one', async (t) => {
  const { calls, server, songs } = setup(t)
  const list = { Id: 'one', Name: 'My list', Type: 'Playlist', MediaType: 'Audio' }
  server.item = async () => list
  listen(list)
  await wait(5)
  const page = top()
  await page.edit(page.items[2], 1)
  assert.equal(calls.at(-1).path, '/Playlists/one/Items/row2/Move/1')
  await page.edit(page.items[1])
  assert.equal(calls.at(-1).query.entryIds, 'row2')
  assert.deepEqual(page.items.map((x) => x.PlaylistItemId), ['row0', 'row1'])
  server.items = async () => ({ Items: [list, { ...list, Id: 'two', MediaType: 'Video' }] })
  addToPlaylist(songs[1])
  await wait(5)
  assert.equal(top().lines[1].items.length, 1)
  top().lines[1].open(list)
  await wait(5)
  assert.equal(calls.at(-1).query.ids, 'B')
  assert.equal(top(), page)
  addToPlaylist({ Id: 'movie', Name: 'Movie', Type: 'Movie' })
  top().key('ok')
  top().input.el.value = ' Watch later '
  await top().save()
  assert.deepEqual(calls.at(-1).body, { Name: 'Watch later', MediaType: 'Video', UserId: 'A', Ids: ['movie'] })
})

test('slow replies cannot restart an abandoned queue, and failure allows retry', async (t) => {
  const { server, songs } = setup(t)
  const ready = server.playbackInfo.bind(server)
  let finish
  server.playbackInfo = () => new Promise((resolve) => { finish = resolve })
  const first = listen(songs[0])
  const old = first.audio
  first.leave()
  finish({ MediaSources: [{ Id: 'A', SupportsDirectPlay: true }] })
  await wait(5)
  assert.equal(old.src, null)
  server.playbackInfo = async () => ({ ErrorCode: 'NotAllowed' })
  const player = listen(songs[1])
  await wait(5)
  assert.match(player.problem, /permission/i)
  server.playbackInfo = ready
  press(top().actions, 'Play')
  await wait(5)
  assert.equal(player.isPaused, false)
  assert.equal(player.problem, '')
  assert.equal(audioCard({ ...songs[1], AlbumId: 'album', AlbumPrimaryImageTag: 'cover' }).picture.includes('/Items/album/Images/Primary'), true)
})

test('a downloaded audiobook plays and saves progress without a round trip to the server, then releases its file', async (t) => {
  const { calls, server } = setup(t)
  const book = { ...track('Book', 'AudioBook'), ImageTags: { Primary: 'image' } }
  const progress = []
  let released = 0
  server.item = () => { throw new Error('No network') }
  server.image = () => { throw new Error('No network') }
  const offline = { url: 'blob:book', onProgress: (now, ended = false) => progress.push([now, ended]), release: () => { released++ } }
  const player = listen(book, { local: true, from: 30, offline })
  assert.equal(player.audio.src, 'blob:book')
  assert.equal(player.now, 30)
  player.seek(90)
  player.toggle(false)
  assert.deepEqual(progress.at(-1), [90, false])
  player.toggle(true)
  player.audio.currentTime = 300
  player.audio.onended()
  assert.deepEqual(progress.at(-1), [300, true])
  assert.equal(released, 1)
  assert.equal(calls.length, 0)
})

test('queue edits preserve the playing entry, timed seeks move by the chosen step and bar subscription can be renewed', async (t) => {
  const { songs } = setup(t)
  const bar = new Buttons([button('Home')])
  bar.whole = bar.list
  const release = watchListening(bar)
  const player = listen(songs[0], { queue: songs.slice(1) })
  await wait(5)
  release()
  const again = watchListening(bar)
  assert.equal(bar.list.filter((x) => x.key === 'listening').length, 1)
  const now = top()
  now.key('down')
  assert.equal(now.line, now.timeline)
  now.key('right')
  now.key('right')
  assert.equal(player.now, 2 * prefs.skipForward)
  const entry = player.queue[0]
  player.move(entry, 1)
  assert.equal(player.at, 1)
  assert.equal(player.item.Id, 'A')
  press(now.options, 'Clear upcoming')
  assert.equal(player.after, false)
  assert.equal(player.queue.length, 2)
  player.previous()
  assert.equal(player.now, 0)
  player.previous()
  assert.equal(player.item.Id, 'B')
  player.leave()
  assert.equal(bar.list.length, 1)
  again()
})

test('artist and genre pages use their respective Jellyfin filters, with albums separate from playable tracks', async (t) => {
  const { calls, server } = setup(t)
  server.similar = async () => []
  for (const [Type, key] of [['MusicArtist', 'artistIds'], ['MusicGenre', 'genreIds']]) {
    const folder = { Id: 'Ada', Type, MediaType: 'Audio', Name: 'Ada' }
    server.item = async () => folder
    listen(folder)
    await wait(5)
    assert.ok(top().songs)
    assert.ok(calls.some((x) => x.query[key] === 'Ada' && x.query.includeItemTypes === 'Audio,AudioBook'))
    close()
  }
})

test('remembered speed follows the account and turning the setting off restores normal playback', async (t) => {
  const { songs } = setup(t)
  prefs.rememberSpeed = true
  t.after(() => { prefs.rememberSpeed = false })
  const first = listen(songs[0])
  await wait(5)
  first.speed(1.5, true)
  const again = listen(songs[1])
  await wait(5)
  assert.equal(again.audio.playbackRate, 1.5)
  prefs.rememberSpeed = false
  const normal = listen(songs[0])
  await wait(5)
  assert.equal(normal.audio.playbackRate, 1)
})

test('Play on sends the current time and remaining queue, pausing music only after the other device accepts', async (t) => {
  const { server, calls, songs } = setup(t)
  const { Devices } = await import('../src/devices.js')
  const mac = { Id: 'mac', UserId: server.user, DeviceId: 'another', DeviceName: 'Mac', PlayableMediaTypes: ['Audio'] }
  server.sessions = async () => [mac]
  app.devices = new Devices(server)
  const p = listen(songs[1], { items: songs, at: 1 })
  await wait(5)
  press(top().options, 'Play on')
  await wait(5)
  close()
  assert.equal(p.isPaused, false)
  press(top().options, 'Play on')
  await wait(5)
  p.audio.currentTime = 81
  await top().pick(mac)
  const sent = calls.find((x) => x.path === '/Sessions/mac/Playing')
  assert.equal(sent.query.itemIds, 'B,C')
  assert.equal(sent.query.startPositionTicks, 81 * TICKS)
  assert.equal(p.isPaused, true)
})
