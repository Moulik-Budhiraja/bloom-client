import './setup'
import assert from 'node:assert/strict'
import { readdirSync, readFileSync } from 'node:fs'
import { test } from 'node:test'
import * as history from '../src/wrapped/history.js'
import moments from '../src/wrapped/moments.json'
import * as scenes from '../src/wrapped/scene.js'
import * as show from '../src/wrapped/slides.js'
import { beatsOf, nameOf, Sound } from '../src/wrapped/sound.js'
import { Story } from '../src/wrapped/story.js'

const TICKS = history.TICKS
const film = (Id: string, at: string | null = '2026-04-15T12:00:00Z', more = {}): any => ({ Id, Type: 'Movie', Name: Id, RunTimeTicks: 60 * TICKS, ImageTags: { Primary: 'p' }, UserData: { Played: true, LastPlayedDate: at, PlayCount: 1 }, ...more })
const episode = (id: string, show?: string, at = '2026-02-02T12:00:00Z') => film(id, at, { Type: 'Episode', SeriesName: show, SeriesId: show, SeriesPrimaryImageTag: 'p' })
/** A server with these titles, which gives as many at a time as it's asked for, or fewer. */
const serve = (items: any[], most = Infinity) => async (_: string, { startIndex, limit }: any) => ({ Items: items.slice(startIndex, startIndex + Math.min(limit, most)), TotalRecordCount: items.length })
const year = async (items: any[]) => history.summarize((await history.loadYears(serve(items), 'me'))[0])

// MARK: What was watched

test('a long history is read to its end and only once', async () => {
  const asked: any[] = [], items = Array.from({ length: 1201 }, (_, i) => film(String(i)))
  items.push(items[0], film('old', '2022-06-15T12:00:00.1234567'))
  const years = await history.loadYears(async (path: string, query: any) => { asked.push([path, query.userId, query.isPlayed, query.startIndex]); return serve(items)(path, query) }, 'me')
  assert.deepEqual(asked, [['/Items', 'me', true, 0], ['/Items', 'me', true, 500], ['/Items', 'me', true, 1000]])
  assert.deepEqual(years.map((one: any) => [one.year, one.plays.length]), [[2026, 1201], [2022, 1]])
})
test('half a history is never shown as a whole one', async () => {
  const items = Array.from({ length: 700 }, (_, i) => film(String(i)))
  // A server that ignores where to go on from, and one that stops early.
  await assert.rejects(history.loadYears(async () => ({ Items: items.slice(0, 500), TotalRecordCount: 700 }), 'me'))
  await assert.rejects(history.loadYears(async (_: string, { startIndex }: any) => ({ Items: startIndex ? [] : items.slice(0, 500), TotalRecordCount: 700 }), 'me'))
  assert.equal((await history.loadYears(serve(items, 40), 'me'))[0].plays.length, 700)
  assert.deepEqual(await history.loadYears(serve([]), 'me'), [])
})
test('what has no real date, was never played or lies ahead stays out', async () => {
  const items = [film('good'), film('none', null), film('never', '0001-01-01T00:00:00Z'), film('bad', '2026-02-30T00:00:00Z'), film('ahead', '9999-09-01T00:00:00Z'), film('unseen', undefined, { UserData: { Played: false, LastPlayedDate: '2026-04-15T12:00:00Z' } }), film('song', undefined, { Type: 'Audio' })]
  const years = await history.loadYears(serve(items), 'me')
  assert.deepEqual(years.map((one: any) => one.plays.map((play: any) => play.item.Id)), [['good']])
})
test('someone who has left the page is asked nothing more for', async () => {
  let asked = 0, isWanted = true
  assert.deepEqual(await history.loadYears(async (path: string, query: any) => { asked++; isWanted = false; return serve(Array.from({ length: 900 }, (_, i) => film(String(i))))(path, query) }, 'me', () => isWanted), [])
  assert.equal(asked, 1)
})
test('a shelf that was ticked off at once counts for the year, but not for a month', async () => {
  const shelf = ['00:00', '00:40', '01:50', '02:10'].map((time, i) => film(`shelf${i}`, `2026-09-01T10:${time}Z`)), two = [film('a', '2026-09-02T10:00:00Z'), film('b', '2026-09-02T10:00:20Z')]
  const data = await year([...shelf, ...two])
  assert.equal(data.movies.length, 6)
  assert.deepEqual(data.months.map((one: any[]) => one.length).filter(Boolean), [2])
})
test('genres count once for each title, and shows go by their episodes', async () => {
  const data = await year([episode('a', 'Echo'), episode('b', 'Echo'), episode('c', 'Alpha'), episode('d'), film('one', undefined, { Genres: ['Action', ' Action', 'Drama'] }), film('two', undefined, { Genres: ['Drama'], RunTimeTicks: 100 * TICKS }), film('three', undefined, { UserData: { Played: true, LastPlayedDate: '2026-04-15T12:00:00Z', PlayCount: 9 } })])
  assert.deepEqual(data.genres, [['Drama', 2], ['Action', 1]])
  assert.deepEqual(data.shows.map((one: any) => [one.item.Name, one.episodes.length]), [['Echo', 2], ['Alpha', 1]])
  assert.equal(data.longest.Id, 'two')
  assert.deepEqual([data.favorite.item.Id, data.favorite.plays], ['three', 9])
  assert.equal(data.seconds, 6 * 60 + 100)
})
test('the star is who was in most of the movies, and then who had the bigger parts', async () => {
  const people = (...names: string[]) => names.map((Name) => ({ Id: Name, Name, Type: 'Actor', PrimaryImageTag: 't' })), all: Record<string, any[]> = { a: people('Extra', 'Lead'), b: people('Lead', 'Extra'), c: [...people('Lead'), { Name: 'Boss', Type: 'Director' }] }
  const cast = await history.findCast(async (_: string, { ids }: any) => ({ Items: ids.split(',').map((Id: string) => ({ Id, People: all[Id] })) }), 'me', ['a', 'b', 'c'].map((id) => film(id)))
  assert.deepEqual(cast.map((one: any) => [one.name, one.movies.length]), [['Lead', 3], ['Extra', 2]])
})
test('of many movies the server lists the cast of a few, one request at a time', async () => {
  const movies = Array.from({ length: 300 }, (_, i) => film(String(i))), asked: any[] = []
  let running = 0
  const cast = await history.findCast(async (_: string, query: any) => {
    assert.equal(++running, 1)
    await new Promise((resolve) => setTimeout(resolve))
    running--
    asked.push(query)
    if (query.personIds) return { Items: movies.filter((x) => (query.personIds === 'Often' ? Number(x.Id) % 3 === 0 : Number(x.Id) % 10 === 0)).concat(film('last year')) }
    return { Items: query.ids.split(',').map((Id: string) => ({ Id, People: [Number(Id) % 3 === 0 && 'Often', Number(Id) % 10 === 0 && 'Seldom'].filter(Boolean).map((Name) => ({ Id: Name, Name, Type: 'Actor' })) })) }
  }, 'me', movies)
  assert.deepEqual(cast.map((one: any) => [one.name, one.movies.length]), [['Often', 100], ['Seldom', 30]])
  assert.equal(asked.flatMap((one) => one.ids?.split(',') ?? []).length, 48)
  assert.ok(asked.length <= 14)
})

// MARK: Scenes

const said = (...lines: [number, string][]) => lines.map(([at, Text]) => ({ StartPositionTicks: at * TICKS, EndPositionTicks: (at + 2) * TICKS, Text }))
test('a line is found however the subtitles write it', () => {
  const words = said([3, '<i>Hey.</i>'], [10, 'MILES: What’s up,'], [12, '[wind howls]\nDANGER?'], [300, "what's up danger"])
  assert.deepEqual(scenes.findLine(words, "What's up, danger?"), { from: 10, to: 14 })
  assert.deepEqual(scenes.findLine(words, "What's up, danger?", 290), { from: 300, to: 302 })
  assert.equal(scenes.findLine(words, 'What’s down?'), null)
  // Minutes lie between these two words.
  assert.equal(scenes.findLine(said([10, 'I am'], [200, 'Groot.']), 'I am Groot'), null)
})
const file = (length: number, streams: any[] = []) => ({ Items: [{ Id: 'x', MediaSources: [{ Id: 'x', RunTimeTicks: length * TICKS, MediaStreams: streams }] }] })
const english = { Index: 2, Type: 'Subtitle', IsTextSubtitleStream: true, Language: 'eng' }, moment = { say: 'I am Groot', from: 100, to: 110, of: 5000, lead: 3, tail: 2 }
test('the same cut of a film has its scene where the list says, and no other has to be searched', async () => {
  const asked: string[] = [], scene: any = await scenes.findScene(async (path: string) => { asked.push(path); return file(5000.9, [english]) }, 'me', film('x'), moment)
  assert.deepEqual([scene.from, scene.to, scene.spoken], [100, 110, 103])
  assert.equal(asked.length, 1)
})
test('in another cut the subtitles say where it is, and without them there is no scene', async () => {
  const get = (streams: any[], words: any[]) => async (path: string) => (path === '/Items' ? file(5400, streams) : { TrackEvents: words })
  const scene: any = await scenes.findScene(get([english], said([310, 'I am Groot.'])), 'me', film('x'), moment)
  assert.deepEqual([scene.from, scene.to, scene.spoken], [307, 314, 310])
  assert.equal(await scenes.findScene(get([english], said([310, 'Who are you?'])), 'me', film('x'), moment), null)
  assert.equal(await scenes.findScene(get([{ ...english, IsTextSubtitleStream: false }], []), 'me', film('x'), moment), null)
  assert.equal(await scenes.findScene(async () => ({ Items: [] }), 'me', film('x'), moment), null)
})
/** What Jellyfin answers for a film of an hour in pieces of three seconds. */
const converts = (asked: string[], codecs = ',CODECS="avc1.640028,mp4a.40.2"') => ({
  device: 'mine',
  async fetch(path: string, query?: any) {
    asked.push(path.split('?')[0] + (query ? ` ${query.SegmentContainer} ${query.MaxWidth}` : ''))
    const pieces = Array.from({ length: 1200 }, (_, i) => `#EXTINF:3.000000, nodesc\nhls1/main/${i}.mp4?x=1`)
    return { text: async () => (path.includes('master') ? `#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1${codecs}\nmain.m3u8?DeviceId=mine\n` : ['#EXTM3U', '#EXT-X-MAP:URI="hls1/main/-1.mp4?x=1"', ...pieces, '#EXT-X-ENDLIST'].join('\n')), arrayBuffer: async () => path }
  },
  async remove(path: string, query: any) { asked.push(`end ${path} ${query.deviceId} ${!!query.playSessionId}`) },
})
test('a scene is fetched whole, and then the server is done with it', async () => {
  const asked: string[] = [], one: any = { item: { Id: 'x' }, source: { Id: 's' }, from: 100, to: 106.5 }
  await scenes.makeScene(one, converts(asked), 1280)
  // The head comes after the first part, as the server begins where it's first asked to.
  assert.deepEqual(asked, ['/videos/x/master.m3u8 mp4 1280', '/videos/x/main.m3u8', ...[33, -1, 34, 35].map((i) => `/videos/x/hls1/main/${i}.mp4`), 'end /Videos/ActiveEncodings mine true'])
  assert.deepEqual(one.film, { kind: 'video/mp4; codecs="avc1.640028,mp4a.40.2"', parts: [-1, 33, 34, 35].map((i) => `/videos/x/hls1/main/${i}.mp4?x=1`), start: 99 })
})
test('a scene that nobody waits for any more is let go, and so is one that fails', async () => {
  const asked: string[] = [], one: any = { item: { Id: 'x' }, source: { Id: 's' }, from: 100, to: 130 }
  await scenes.makeScene(one, converts(asked), 1280, () => false)
  assert.ok(!one.film)
  assert.deepEqual([asked.length, asked.at(-1)], [5, 'end /Videos/ActiveEncodings mine true'])
  asked.length = 0
  await assert.rejects(scenes.makeScene(one, { ...converts(asked), fetch: async () => { throw new Error('500') } }, 1280))
  assert.ok(!one.film)
  assert.deepEqual(asked, ['end /Videos/ActiveEncodings mine true'])
})
test('scenes are made one at a time', async () => {
  const asked: string[] = [], story = Object.assign(Object.create(Story.prototype), { turn: 1, isGone: false, host: converts(asked) }), all = ['a', 'b'].map((Id) => ({ item: { Id }, source: { Id }, from: 10, to: 14 })) as any[]
  for (const one of all) story.make(one)
  story.make(all[0])
  await story.queue
  assert.ok(all[0].film && all[1].film)
  assert.equal(asked.filter((x) => x.startsWith('end ')).length, 2)
  assert.ok(asked.findIndex((x) => x.startsWith('/videos/b/')) > asked.findIndex((x) => x.startsWith('end ')))
})
test('black bars in the picture are found, and a dark picture isn’t taken for them', () => {
  const rows = (bar: number, light = 200, foot = bar) => Array.from({ length: 90 }, (_, i) => (i < bar || i >= 90 - foot ? 3 : light))
  assert.equal(scenes.barsOf(rows(11)), 11 / 90)
  assert.equal(scenes.barsOf(rows(0)), 0)
  assert.equal(scenes.barsOf(rows(1)), 0)
  // Something dark at the foot alone is part of the film.
  assert.equal(scenes.barsOf(rows(0, 200, 20)), 0)
  assert.equal(scenes.barsOf(rows(0, 10)), null)
  assert.equal(scenes.barsOf(rows(35)), null)
})

test('a scene isn’t taken for the one before it while its first picture is still missing', () => {
  const page = globalThis as { document?: unknown }, before = page.document
  // Whether each row of the canvas is bright. It keeps what was drawn on it last.
  let drawn = Array(90).fill(0), picture: number[] | null = null
  const paper = { clearRect: () => { drawn = Array(90).fill(0) }, drawImage: () => { if (picture) drawn = picture }, getImageData: () => ({ data: Uint8ClampedArray.from(drawn.flatMap((x) => Array(24 * 4).fill(x))) }) }
  page.document = { createElement: () => ({ setAttribute() {}, removeAttribute() {}, addEventListener() {}, pause() {}, load() {}, getContext: () => paper }) }
  try {
    const film = new scenes.Film({ playing() {}, failed() {} })
    picture = Array(90).fill(200)
    film.look()
    assert.deepEqual([film.hasLooked, film.bars], [true, 0])
    film.close()
    picture = null
    assert.equal(film.look(), false)
    assert.equal(film.hasLooked, false)
    picture = Array.from({ length: 90 }, (_, y) => (y < 10 || y >= 80 ? 0 : 200))
    assert.equal(film.look(), true)
    assert.equal(film.bars, 10 / 90)
  } finally { page.document = before }
})
test('a line is shown in two parts that say all of it', () => {
  for (const line of ['I am Groot', 'What’s up, danger?', 'You sit on a throne of lies.', 'No.']) assert.equal(show.halves(line).join(' '), line)
  assert.equal(show.halves('You sit on a throne of lies.').length, 2)
})

// MARK: Songs

test('beats are where the drum is', () => {
  const rate = 6000, samples = new Float32Array(rate * 2)
  for (const at of [0.5, 1.5]) for (let i = 0; i < 300; i++) samples[at * rate + i] = Math.sin(i / 12) * (1 - i / 300)
  const beats = beatsOf(samples, rate), hardest = (from: number, to: number) => Math.max(...beats.slice(from * 60, to * 60))
  assert.ok(hardest(0.5, 0.7) > 0.9 && hardest(1.5, 1.7) > 0.9)
  assert.ok(hardest(0.1, 0.45) < 0.05 && hardest(1.2, 1.45) < 0.1)
})
test('a song has its own name, not all that a shop adds', () => {
  for (const [long, short, title] of [
    ['Sunflower (Spider-Man: Into the Spider-Verse)', 'Sunflower', 'Spider-Man: Into the Spider-Verse'], ['Lift Me Up (From Black Panther: Wakanda Forever - Music From and Inspired By)', 'Lift Me Up'],
    ['Hero (Motion Picture Version) [feat. Josey Scott]', 'Hero'], ['Sweet Dreams (Are Made of This) [2005 Remaster]', 'Sweet Dreams (Are Made of This)'], ['(I’ve Had) The Time of My Life', '(I’ve Had) The Time of My Life', 'Dirty Dancing'],
    ['Don’t You (Forget About Me)', 'Don’t You (Forget About Me)', 'The Breakfast Club'], ['(Up)', '(Up)', 'Up'],
    ['New Avengers - Avengers:Age of Ultron', 'New Avengers', 'Avengers: Age of Ultron'], ['Thor:The Dark World', 'Thor: The Dark World', 'Thor: The Dark World'], ['4:44 - Live', '4:44 - Live', 'Up'],
  ]) assert.equal(nameOf(long, title), short)
})
test('a song whose address is gone is looked up again, and one that is gone too is searched for', async (t) => {
  const node = () => ({ connect() {}, gain: {} }), asked: string[] = [], real = globalThis.fetch
  const song = (id: number) => ({ trackId: id, trackName: `Song ${id}`, artistName: 'Someone', previewUrl: `https://songs/${id}`, collectionName: 'Heat (Motion Picture Soundtrack)' })
  class Context { state = 'running'; destination = {}; createGain = node; decodeAudioData = async () => ({ duration: 30, sampleRate: 600, getChannelData: () => new Float32Array(600) }) }
  ;(globalThis as any).window = Object.assign(globalThis, { AudioContext: Context })
  let known: number[] = []
  globalThis.fetch = (async (url: string) => {
    asked.push(url)
    if (url.startsWith('https://songs/')) return { ok: known.includes(Number(url.slice(14))), status: 404, arrayBuffer: async () => new ArrayBuffer(8) }
    return { ok: true, json: async () => ({ results: url.includes('lookup') ? (known.includes(7) ? [song(7)] : []) : [{ ...song(5), collectionName: 'Other' }, song(9)] }) }
  }) as any
  t.after(() => { globalThis.fetch = real })
  const heat = { id: 7, name: 'Old', preview: 'https://songs/1', title: 'Heat' }
  known = [1]; assert.equal((await new Sound().load(heat) as any).song.preview, 'https://songs/1')
  known = [7]; assert.equal((await new Sound().load(heat) as any).song.preview, 'https://songs/7')
  known = [9]; assert.equal((await new Sound().load(heat) as any).song.name, 'Song 9')
  known = [9]; assert.equal((await new Sound().load({ title: 'Heat' }) as any).song.name, 'Song 9')
  known = []; assert.equal(await new Sound().load(heat), null)
  // Nothing but the title goes out.
  assert.ok(asked.filter((url) => url.includes('search')).every((url) => new URL(url).searchParams.get('term') === 'Heat soundtrack'))
})

// MARK: The order of things

/** The part of the show that decides what comes next. */
function order(slides: any[]) {
  const seen: string[] = [], story = Object.assign(Object.create(Story.prototype), { slides, at: -1, finding: null, scenes: slides.map((x) => x.next).filter(Boolean), enter(slide: any) { seen.push(slide.id ?? slide.name) }, prepare() {} })
  return { story, seen, run() { for (let n = 0; n < 30 && !(story.slides[story.at]?.waits); n++) story.go(story.at + 1) } }
}
const plain = (id: string) => ({ id }), scene = (id: string, isMade: boolean) => { const next: any = { film: isMade ? {} : null }; return { id, isScene: true, next, test: (x: any) => x === next } }, end = { id: 'end', waits: true }
test('scenes that aren’t there yet let others go first, also when none of them is', () => {
  const late = scene('late', false), { story, seen } = order([plain('one'), late, scene('later', false), plain('two'), plain('three'), end])
  story.go(0); story.go(1)
  assert.deepEqual(seen, ['one', 'two'])
  late.next.film = {}
  story.go(2); story.go(3); story.go(4)
  assert.deepEqual(seen, ['one', 'two', 'late', 'three', 'end'])
})
test('the show ends when nothing that’s left comes', () => {
  const { seen, run } = order([plain('one'), scene('a', false), scene('b', false), { id: 'q', make: () => {} }, end])
  run()
  assert.deepEqual(seen, ['one', 'end'])
})
test('the scene of a line waits for the line, also when that is late', () => {
  const line: any = { id: 'line', name: 'line', make: true }, its: any = { ...scene('its scene', true), after: line }, { story, seen } = order([plain('one'), line, its, plain('two'), plain('three'), end])
  story.go(0); story.go(1)
  line.made = { id: 'line', name: 'line' }
  story.go(2); story.go(3); story.go(4); story.go(5)
  assert.deepEqual(seen, ['one', 'two', 'line', 'its scene', 'three', 'end'])
})
test('a line and the scene it’s from stay together', () => {
  const line = { id: 'line', name: 'line', make: true, made: { id: 'line', name: 'line' } }, { seen, run } = order([scene('late', false), line, scene('its scene', true), plain('two'), end])
  run()
  assert.deepEqual(seen.slice(0, 2), ['line', 'its scene'])
})
test('going back passes over what can’t be shown again', () => {
  const { story, seen } = order([plain('cover'), { id: 'leader', isAside: true }, plain('one'), scene('a', true), plain('two'), end])
  story.go(0); story.go(1); story.go(2); story.go(3); story.go(4)
  story.slides[3].scene.isBroken = true
  story.go(3, -1); story.go(1, -1)
  assert.deepEqual(seen.slice(-2), ['one', 'cover'])
})
test('a scene is only shown once, and one that can’t be made leaves its place', () => {
  const [a, b] = [{ film: {} }, { film: null, isBroken: false }], place = (id: string) => ({ id, isScene: true, test: () => true }), { story, seen } = order([plain('one'), place('first'), plain('two'), place('second'), plain('three'), end])
  story.scenes = [b, a]
  story.go(0); story.go(1)
  assert.equal(story.slides[1].scene, a)
  b.isBroken = true
  story.go(2); story.go(3); story.go(4)
  assert.deepEqual(seen, ['one', 'first', 'two', 'three', 'end'])
})
test('the other answers of a question don’t give it away', () => {
  const all = ['Up', 'Heat', 'Danger Close', 'Alien', 'Drive'].map((name) => film(name)), roll = { shuffle: (list: any[]) => list }
  assert.deepEqual(show.others(all[0], all, roll as any, 'What’s Up Danger').map((one: any) => one.Name), ['Heat', 'Alien', 'Drive'])
  assert.ok(show.isGivenAway({ say: 'I am Iron Man.', item: { Name: 'Iron Man' } } as any))
  assert.ok(!show.isGivenAway({ say: 'I know him.', item: { Name: 'Elf' } } as any))
})

// MARK: What it brings along

test('the list of scenes and songs is sound', () => {
  const all = Object.entries(moments as Record<string, any>)
  assert.ok(all.length > 100)
  for (const [key, one] of all) {
    assert.match(key, /^(movie|tv)\/\d+$/)
    assert.ok(one.title && one.year > 1880, key)
    for (const moment of one.moments) {
      assert.ok(moment.say || moment.of, key)
      if (moment.of) assert.ok(moment.from >= 0 && moment.to - moment.from >= 4 && moment.to - moment.from <= 22 && moment.to < moment.of, `${key} ${moment.say}`)
      if (key.startsWith('tv')) assert.ok(moment.season >= 0 && moment.episode > 0, key)
    }
    if (one.song) assert.ok(one.song.id > 0 && one.song.name && one.song.by && /^https:\/\/[a-z0-9-]+\.itunes\.apple\.com\//.test(one.song.preview), key)
  }
})
test('its styles and those of the apps around it leave each other alone', () => {
  const folder = `${process.env.PWD}/src`, classes = (css: string) => new Set(Array.from(css.replace(/\/\*[^]*?\*\//g, '').replace(/\{[^{}]*\}/g, '{}').matchAll(/\.([a-zA-Z][\w-]*)/g), (one) => one[1]))
  const mine = classes(readFileSync(`${folder}/wrapped/wrapped.css`, 'utf8'))
  assert.ok(mine.size > 40)
  assert.deepEqual([...mine].filter((name) => name !== 'wrapped-show' && !name.startsWith('w-')), [])
  for (const name of readdirSync(`${folder}/styles`)) assert.deepEqual([...classes(readFileSync(`${folder}/styles/${name}`, 'utf8'))].filter((one) => mine.has(one)), [], name)
})
