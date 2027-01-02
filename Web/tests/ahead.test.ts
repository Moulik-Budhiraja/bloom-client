import { serve, tell, until, wait, type Asked } from './setup'
import assert from 'node:assert/strict'
import { after, beforeEach, test } from 'node:test'
import type { Item } from '../src/api/types'
import { playback } from '../src/player/playback'
import * as accounts from '../src/state/accounts'
import { libraries } from '../src/state/app'
import { listKey, savedQuery, saveTab } from '../src/state/library'
import { fetchAhead, have, keyFor, pressing, store } from '../src/state/pages'
import { favoritesRequest, titleRequest } from '../src/state/requests'
import { note } from '../src/state/router'
import { Ahead } from '../src/ui/ahead'

// It looks again every few minutes, which isn't worth waiting for here.
const later = globalThis.setTimeout
globalThis.setTimeout = ((run: () => void, time = 0) => { const timer = later(run, time); if (time > 10_000) timer.unref(); return timer }) as typeof setTimeout
const film = (Id: string, more = {}): Item => ({ Id, Type: 'Movie', Name: Id, ImageTags: {}, UserData: { PlaybackPositionTicks: 0 }, ...more }) as Item
let asked: Asked[] = [], ahead: Ahead
const answer = ({ path }: Asked) => (path.endsWith('/PlaybackInfo') ? { PlaySessionId: 's', MediaSources: [{ Id: '1', Container: 'mp4', SupportsDirectPlay: true, MediaStreams: [] }] } : /^\/Items\/[^/]+$/.test(path) ? film(path.split('/')[2]) : path === '/Users/Me' ? { Id: 'ada', Name: 'Ada', Policy: {} } : { Items: [] })
/** The titles whose pages were asked for, in that order. */
const pages = () => asked.flatMap(({ path }) => /^\/Items\/([^/]+)$/.exec(path)?.[1] ?? []), lookedUp = () => asked.flatMap(({ path }) => /^\/Items\/([^/]+)\/PlaybackInfo$/.exec(path)?.[1] ?? [])
asked = serve(answer)
accounts.add({ User: { Id: 'ada', Name: 'Ada' }, AccessToken: 'token-a' } as never)
beforeEach(async () => { ahead?.reset(); ahead?.away(true); playback.forget(); store.clear(); await wait(20); asked = serve(answer); ahead = new Ahead() })
after(() => { ahead.reset(); ahead.away(true); playback.stop(); accounts.showSignIn() })

test('the first page warmed for a music library matches its saved tab', async (t) => {
  const music = { Id: 'music', CollectionType: 'music' }
  libraries.value = [music]
  t.after(() => { libraries.value = [] })
  saveTab('ada/music', 'Songs')
  ahead.places()
  await until(() => store.get(keyFor(listKey(savedQuery(music, 'ada')))))
  assert.deepEqual(asked.filter(({ query }) => query.get('parentId') === music.Id).map(({ query }) => query.get('includeItemTypes')), ['Audio'])
})

test("what's on the screen comes before what isn't", async () => {
  ahead.further([film('far1'), film('far2')], 'poster' as never, 200, true)
  ahead.shown(film('left')); ahead.shown(film('near1')); ahead.shown(film('near2'))
  ahead.hidden(film('left'))
  await until(() => pages().length === 5)
  assert.deepEqual(pages(), ['near1', 'near2', 'left', 'far1', 'far2'].sort((a, b) => pages().indexOf(a) - pages().indexOf(b)))
  assert.deepEqual(pages().slice(0, 2), ['near1', 'near2'])
  // They're there now, so nobody asks again.
  ahead.shown(film('near1'))
  await wait(300)
  assert.equal(pages().length, 5)
})
test('nothing is fetched while a video plays, and it goes on after that', async () => {
  ahead.rest(true)
  ahead.shown(film('one'))
  ahead.point(film('two'))
  await wait(350)
  assert.equal(asked.length, 0)
  ahead.rest(false)
  await until(() => pages().includes('one'))
})
test('resting on a title gets it ready to be played, and passing over it does nothing', async () => {
  ahead.point(film('passed'))
  ahead.leave(film('passed'))
  ahead.point(film('wanted'))
  await until(() => lookedUp().length)
  assert.deepEqual(lookedUp(), ['wanted'])
  assert.ok(!pages().includes('passed'))
  assert.ok(playback.readyFor(film('wanted')).isKnown)
})
test('resting on a channel starts nothing on the server, and nor does a recording that is still running', async () => {
  for (const Type of ['TvChannel', 'LiveTvChannel', 'Program', 'LiveTvProgram']) {
    const channel = film(Type, { Type, MediaType: 'Video', IsFolder: false })
    ahead.point(channel); await wait(350); ahead.leave(channel)
    ahead.press(channel, true); await wait(100); ahead.release()
    ahead.offer([channel]); await wait(30); ahead.offer([])
  }
  assert.deepEqual(lookedUp(), [])
  // What only the server can open is left for when it's played.
  asked = serve((one) => (one.path.endsWith('/PlaybackInfo') ? { PlaySessionId: 's', MediaSources: [{ Id: '1', Container: 'ts', SupportsTranscoding: true, RequiresOpening: true, MediaStreams: [] }] } : answer(one)))
  const recording = film('recording', { Type: 'Recording' })
  ahead.point(recording)
  await until(() => lookedUp().length)
  await until(() => !playback.readyFor(recording).isKnown)
  assert.ok(asked.filter((one) => one.path.endsWith('/PlaybackInfo')).every((one) => one.body.AutoOpenLiveStream === false))
})
test('a pointer on its way somewhere else shows no interest until it slows down', async () => {
  let x = 0
  tell('pointermove', { clientX: x, clientY: 0 })
  ahead.point(film('crossed'))
  for (let i = 0; i < 12; i++) { await wait(15); tell('pointermove', { clientX: x += 400, clientY: 0 }) }
  assert.deepEqual(pages(), [])
  await until(() => pages().includes('crossed'))
})
test('nothing else is begun until the title that someone reaches for is in', async () => {
  let answered = () => {}
  const slow = new Promise<void>((resolve) => { answered = resolve })
  asked = serve(async (one) => { if (one.path === '/Items/wanted') await slow; return answer(one) })
  ahead.shown(film('beside'))
  ahead.press(film('wanted'), false)
  await until(() => pages().length)
  await wait(400)
  assert.deepEqual(pages(), ['wanted'])
  answered()
  await until(() => pages().includes('beside'))
})
test("a page that's open and the first of what's going on are ready to be played", async () => {
  ahead.offer([film('half1'), film('half2')])
  await until(() => lookedUp().length === 2)
  assert.deepEqual(lookedUp(), ['half1', 'half2'])
  ahead.open(film('page'))
  await until(() => lookedUp().includes('page'))
  // The server may say that someone's place in it moved. Then it's looked up again.
  playback.forget(['page'])
  ahead.again()
  await until(() => lookedUp().filter((id) => id === 'page').length === 2)
})
test('a page that is fetched ahead is fetched once, and a copy from last time will do', async () => {
  let count = 0
  const owner = accounts.client.value!, request = { key: 'thing', fetch: async () => { count++; await wait(20); return count } }
  await Promise.all([fetchAhead(request, owner), fetchAhead(request, owner), have(request, owner)])
  assert.equal(count, 1)
  store.expire()
  await have(request, owner)
  assert.equal(count, 1)
  await fetchAhead(request, owner)
  assert.equal(store.get(keyFor('thing')), 2)
  // What someone else asked for isn't kept for the one who's here now.
  await fetchAhead({ ...request, key: 'other' }, {} as never)
  assert.equal(store.get(keyFor('other')), undefined)
})
test('what was asked for before something changed is out of date when it comes in', async () => {
  let count = 0
  const owner = accounts.client.value!, times = [60, 10, 10], request = { key: 'changed', fetch: async () => { const mine = count++; await wait(times[mine]); return mine } }, key = keyFor('changed')
  const early = fetchAhead(request, owner)
  store.expire()
  // Someone who asks now gets a new one, and the old one doesn't replace that when it's in at last.
  await fetchAhead(request, owner)
  assert.deepEqual([count, store.get(key)], [2, 1])
  await early
  assert.equal(store.get(key), 1)
  assert.ok(store.age(key) < 60)
  // Alone it's better than nothing, but nobody takes it for a fresh one.
  store.clear()
  const alone = fetchAhead(request, owner)
  store.expire()
  await alone
  assert.equal(store.get(key), 2)
  assert.ok(store.age(key) > 60)
})
test('going back from an episode to its show leaves the show ready to be played', async () => {
  const leave = ahead.open(film('episode'))
  await until(() => lookedUp().includes('episode'))
  ahead.open(film('episode'))
  leave()
  playback.forget(['episode'])
  ahead.again()
  await until(() => lookedUp().filter((id) => id === 'episode').length === 2)
})
test('a page for later asks for two things at a time, until someone opens it', async () => {
  let open = 0, most = 0, go = () => {}
  const gate = new Promise<void>((resolve) => { go = resolve }), owner = accounts.client.value!
  serve(async () => { open++; most = Math.max(most, open); await gate; open--; return { Items: [] } })
  const request = { key: 'parts', fetch: (from: typeof owner) => Promise.all(['a', 'b', 'c', 'd', 'e'].map((id) => from.item(id))) }
  const later = fetchAhead(request, owner)
  await until(() => most > 1)
  await wait(30)
  assert.equal(most, 2)
  const now = fetchAhead(request, owner, 60, true)
  await until(() => most > 4)
  go()
  assert.deepEqual(await Promise.all([later, now]), [true, true])
})
test("a page that's open and empty comes before what might be opened", async () => {
  pressing.value++
  ahead.shown(film('later'))
  await wait(350)
  assert.deepEqual(pages(), [])
  pressing.value--
  await until(() => pages().includes('later'))
})
test('what came to nothing is tried again the next time it is seen', async () => {
  serve((one) => (asked.push(one), new Response(null, { status: 502 })))
  ahead.shown(film('one'))
  await until(() => pages().length)
  await wait(50)
  const before = pages().length
  asked = serve(answer)
  ahead.shown(film('one'))
  await until(() => store.get(keyFor('title/one')))
  assert.ok(before > 0)
})
test('on mobile data only what is on the screen is fetched', async (t) => {
  Object.defineProperty(navigator, 'connection', { value: { type: 'cellular' }, configurable: true })
  t.after(() => { Object.defineProperty(navigator, 'connection', { value: undefined, configurable: true }) })
  ahead.further([film('far')], 'poster' as never, 200, true)
  ahead.shown(film('here'))
  await until(() => pages().includes('here'))
  await wait(300)
  assert.ok(!pages().includes('far'))
  // Back on a line that costs nothing.
  Object.defineProperty(navigator, 'connection', { value: { type: 'wifi' }, configurable: true })
  ahead.shown(film('near'))
  await until(() => pages().includes('far'))
})
test('favourites are one search for all kinds, and in the same order as before', async () => {
  const searches: string[] = []
  serve((one) => {
    if (one.path === '/Items') { searches.push(one.query.get('includeItemTypes')!); return { Items: [{ Id: 'song', Type: 'Audio' }, { Id: 'clip', Type: 'MusicVideo' }, { Id: 'b', Type: 'Movie' }, { Id: 'c', Type: 'Movie' }, { Id: 'video', Type: 'Video' }] } }
    return { Items: one.path === '/Persons' ? [{ Id: 'someone', Type: 'Person' }] : [] }
  })
  const found = await favoritesRequest.fetch(accounts.client.value!, new AbortController().signal)
  assert.deepEqual(found.map((one) => [one.name, ...one.items.map((item) => item.Id)]), [['Movies', 'b', 'c'], ['Videos', 'clip', 'video'], ['Songs', 'song'], ['People', 'someone']])
  assert.deepEqual(searches, ['Movie,Series,Episode,BoxSet,Video,MusicVideo,MusicAlbum,Audio,Playlist,Book,AudioBook,Photo'])
})
test('covers for later come two at a time, and more once they come quickly', async (t) => {
  let open = 0, most = 0, done = 0, takes = 200
  class Picture { naturalWidth = 1; onload = () => {}; decode = async () => {}; set src(_: string) { most = Math.max(most, ++open); setTimeout(() => { open--; done++; this.onload() }, takes) } }
  Object.defineProperty(globalThis, 'Image', { value: Picture, configurable: true })
  t.after(() => { Object.defineProperty(globalThis, 'Image', { value: undefined, configurable: true }) })
  const some = (name: string, count: number) => Array.from({ length: count }, (_, i) => ({ item: film(`${name}${i}`, { ImageTags: { Primary: 'tag' } }) }))
  ahead.near(some('slow', 6))
  await until(() => done === 6)
  assert.equal(most, 2)
  takes = 1
  ahead.near(some('quick', 40))
  await until(() => done === 46)
  assert.deepEqual([most, open], [6, 0])
})
test('titles that were fetched ahead never push out what everything starts from', () => {
  store.set('ada/home', 1); store.set('ada/library/films', 2); store.set('ada/title/opened', 3)
  for (let i = 0; i < 400; i++) { store.set(`ada/title/${i}`, i); store.get('ada/title/opened') }
  assert.deepEqual(['home', 'library/films', 'title/opened', 'title/399', 'title/0'].map((key) => store.get(`ada/${key}`)), [1, 2, 3, 399, undefined])
  assert.ok(store.entries.size < 170)
})
test('what belongs to a show is asked for along with it when its card was clicked, and else once it says what it is', async () => {
  const show = { Id: 'show', Type: 'Series', Name: 'Show' } as Item, order: string[] = [], owner = accounts.client.value!, find = (path: string) => order.findIndex((one) => one.startsWith(path))
  const answers = (asked: Asked) => {
    order.push(asked.path)
    if (asked.path === '/Items/show') return show
    if (asked.path === '/Shows/show/Seasons') return { Items: [{ Id: 'extra', IndexNumber: 0 }, { Id: 's1', IndexNumber: 1 }, { Id: 's2', IndexNumber: 2 }] }
    if (asked.path === '/Shows/NextUp') return { Items: [{ Id: 'e5', Type: 'Episode', SeasonId: 's2' }] }
    if (asked.path === '/Shows/show/Episodes') return { Items: [{ Id: asked.query.get('seasonId') + '-1', Type: 'Episode' }] }
    return { Items: [] }
  }
  serve(answers)
  const stop = new AbortController().signal, first = await titleRequest('show').fetch(owner, stop)
  assert.deepEqual([first.upNext?.Id, first.seasons.length, first.episodes?.s2?.[0].Id], ['e5', 3, 's2-1'])
  assert.equal(order[0], '/Items/show')
  note(show)
  order.length = 0
  let known = 0
  assert.deepEqual(await titleRequest('show', () => { known = order.length }).fetch(owner, stop), first)
  assert.ok(known > 4 && find('/Shows/show/Seasons') < known, `${known} were asked for by the time the show was in`)
})
test('the episodes of a show wait for nothing but its seasons, and one that nobody began with starts with the first of them', async () => {
  const show = { Id: 'new', Type: 'Series', Name: 'New' } as Item, order: string[] = [], owner = accounts.client.value!
  let answered = () => {}
  const slow = new Promise<void>((resolve) => { answered = resolve })
  let hasNone = false
  serve(async (asked) => {
    order.push(asked.path)
    if (asked.path === '/Items/new') { await slow; return show }
    if (asked.path === '/Items/new/Similar') { await slow; return { Items: [] } }
    if (asked.path === '/Shows/new/Seasons') return { Items: [{ Id: 's0', IndexNumber: 0 }, { Id: 's1', IndexNumber: 1 }] }
    if (asked.path === '/Shows/new/Episodes') return { Items: [{ Id: 'special', Type: 'Episode', ParentIndexNumber: 0 }, { Id: 'coming', Type: 'Episode', ParentIndexNumber: 1, LocationType: 'Virtual' }, ...(hasNone ? [] : [{ Id: 'first', Type: 'Episode', ParentIndexNumber: 1 }])] }
    if (asked.query.get('sortBy')?.startsWith('ParentIndexNumber')) return { Items: [{ Id: 'special', ParentIndexNumber: 0 }, { Id: 'later', ParentIndexNumber: 2 }] }
    return { Items: [] }
  })
  note(show)
  const loading = titleRequest('new').fetch(owner, new AbortController().signal)
  await until(() => order.includes('/Shows/new/Episodes'))
  answered()
  const found = await loading
  assert.deepEqual([found.upNext?.Id, found.episodes?.s1?.length, order.filter((one) => one === '/Items').length], ['first', 3, 1])
  // Its first season has nothing to play yet, so the server is asked.
  hasNone = true
  assert.equal((await titleRequest('new').fetch(owner, new AbortController().signal)).upNext?.Id, 'later')
})
