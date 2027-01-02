import { serve, type Media } from './setup'
import { strict as assert } from 'node:assert'
import { test } from 'node:test'
import { Client } from '../src/api/client'
import { TICKS, type Item } from '../src/api/types'
import { engine, localMedia, playback } from '../src/player/playback'
import { client } from '../src/state/accounts'
import { optionsFor, resume, sizes } from '../src/state/download-file'
import { companions, downloadGroups, downloadName, downloads, fileOf, savedFile, sendPlace, type Download } from '../src/state/downloads'
import { change } from '../src/state/preferences'

const movie: Item = { Id: 'movie', Type: 'Movie', RunTimeTicks: 600 * TICKS }
const entry = (item: Item): Download => ({
  item, account: 'a', file: 'file', complete: true, created: 0, bytes: 10, total: 10, progress: 1,
  source: { Id: item.Id, Container: 'mp4', SupportsDirectPlay: true, MediaStreams: [{ Type: 'Video', Index: 0 }] },
})

test('a resumed file must start at the requested byte, end at the last byte and keep its validator', () => {
  const part = (range: string, tag = '"v1"') => new Response(null, { status: 206, headers: { 'Content-Range': range, ETag: tag } })
  assert.deepEqual(resume(part('bytes 20-99/100'), 20, 100, '"v1"'), { start: 20, total: 100, validator: '"v1"' })
  for (const range of ['bytes 0-99/100', 'bytes 20-98/100', 'bytes 20-100/101', 'bytes 20-99/*', '']) assert.throws(() => resume(part(range), 20, 100))
  assert.throws(() => resume(part('bytes 20-99/100', '"v2"'), 20, 100, '"v1"'))
  assert.throws(() => resume(new Response(null, { headers: { 'Content-Length': '30' } }), 0, 100))
  assert.deepEqual(resume(new Response(null, { headers: { ETag: '"v2"', 'Content-Length': '100' } }), 20, 100, '"v1"'), { start: 0, total: 100, validator: '"v2"' })
})

test('smaller downloads fit the source, preserve aspect ratio and save at least ten percent', () => {
  const source = { Container: 'mkv', RunTimeTicks: 600 * TICKS, Size: 300e6, MediaStreams: [{ Type: 'Video', Index: 0, Width: 1920, Height: 800 }, { Type: 'Audio', Index: 1 }] }
  const options = sizes(source)
  assert.deepEqual(options.map((one) => one.name), ['720p', '480p'])
  for (const one of options) {
    assert(one.bytes <= source.Size * .9)
    assert(Math.abs(one.width / one.height - 2.4) < .01)
    assert.equal(one.height % 2, 0)
    assert.equal(one.width % 2, 0)
  }
  assert.deepEqual(sizes({ ...source, Size: 10e6 }), [])
  assert.deepEqual(sizes({ ...source, IsInfiniteStream: true }), [])
  assert.deepEqual(sizes({ ...source, MediaStreams: [{ ...source.MediaStreams[0], DvProfile: 5 }] }), [])
})

test('downloaded episodes and songs play in order, skipping incomplete and unrelated files', () => {
  const episode = (n: number, series = 'show') => entry({ Id: series + n, SeriesId: series, Type: 'Episode', IndexNumber: n % 10, ParentIndexNumber: Math.floor(n / 10) })
  const song = (n: number, album = 'album') => entry({ Id: album + n, AlbumId: album, Type: 'Audio', IndexNumber: n })
  const all = [episode(21), episode(11), episode(12, 'other'), { ...episode(13), complete: false }, song(4), song(2), song(3, 'other')]
  assert.deepEqual(companions(episode(11).item, all).map((one) => one.Id), ['show11', 'show21'])
  assert.deepEqual(companions(song(4).item, all).map((one) => one.Id), ['album2', 'album4'])
})

test('a season queues together and weighs its progress by size without counting finished or failed episodes', () => {
  const episode = (file: string, total: number) => ({ ...entry({ Id: file, SeriesId: 'show', SeriesName: 'Together', Type: 'Episode' }), total, file, complete: false, progress: 0 })
  const first = { ...episode('1', 20), progress: .5 }
  const second = episode('2', 80)
  const failed = { ...episode('3', 100), error: 'No space' }
  const groups = downloadGroups([first, { ...entry(movie), complete: false }, second, failed, { ...episode('4', 200), complete: true }])
  assert.deepEqual(groups.map((one) => one.items.length), [3, 1])
  assert.equal(groups[0].title, 'Together')
  assert.equal(groups[0].entry.progress, .1)
  assert.equal(groups[0].entry.error, undefined)
  assert.equal(downloadGroups([failed, { ...second, error: 'No space' }])[0].entry.error, failed.error)
})

test('offline playback opens the saved file and subtitles without a playback query and keeps server identities separate', async () => {
  const owner = new Client('token', 'a'), other = new Client('other', 'a', 'device', 'https://other', 'other/a')
  client.value = owner
  const asked = serve(() => { throw new Error('offline') })
  const file = new File(['0123456789'], 'movie.mp4')
  const directory = { getFileHandle: () => ({ getFile: async () => file }) }
  Object.defineProperty(navigator, 'storage', { configurable: true, value: { getDirectory: async () => ({ getDirectoryHandle: () => directory }) } })
  try {
    const local = { ...entry(movie), item: { ...movie, UserData: { PlaybackPositionTicks: 80 * TICKS } }, subtitles: { 2: new Blob(['captions']) } }
    downloads.value = [local]
    assert.equal(savedFile(other, movie.Id), undefined)
    assert.equal(savedFile(owner, movie.Id, 'different-version'), undefined)
    assert.equal(savedFile(owner, movie.Id), local)
    await assert.rejects(fileOf({ ...local, bytes: 5 }))
    change({ cinemaMode: true, resumeRewind: 0 })
    await playback.play(movie)
    const video = engine.video as unknown as Media
    assert.match(video.src, /^blob:.*#t=80/)
    assert.match(localMedia.value!.subtitles[2], /^blob:/)
    assert(!asked.some((one) => one.path.includes('/PlaybackInfo') || one.path.includes('/Intros')))
    video.arrives(600)
    playback.stop()
    assert.equal(localMedia.value, null)
  } finally {
    playback.stop()
    client.value = null
    downloads.value = []
    Reflect.deleteProperty(navigator, 'storage')
  }
})

test('a mixed download counts originals left alone and uses the source belonging to the item itself', () => {
  const small = { Size: 10e6, Container: 'mp4', MediaStreams: [{ Type: 'Video', Index: 0, Width: 1920, Height: 1080 }] }
  const big = { ...small, Id: movie.Id, Size: 2500e6 }
  const options = optionsFor([{ ...movie, MediaSources: [small, big] }, { ...movie, Id: 'another', MediaSources: [small] }])
  assert.equal(options[0].bytes, 2510e6)
  const scaled = options.find((option) => option.name === '720p')!
  assert.equal(scaled.conversions!.size, 1)
  assert.equal(scaled.bytes, scaled.conversions!.get(movie.Id)!.bytes + 10e6)
})

test('only report an offline viewing to its own server and never overwrite a newer viewing', async () => {
  const owner = new Client('token', 'a')
  client.value = owner
  const local = { ...entry(movie), pending: { at: 12345, ticks: 20 * TICKS } }
  let seen = 12346
  const asked = serve(() => ({ ...movie, UserData: { LastPlayedDate: new Date(seen).toISOString() } }))
  await sendPlace(owner, { ...local, account: 'another' })
  assert.equal(asked.length, 0)
  await sendPlace(owner, local)
  assert.equal(asked.filter((one) => one.method === 'POST').length, 0)
  seen = 12344
  await sendPlace(owner, local)
  assert.equal(asked.at(-1)?.path, '/Sessions/Playing/Stopped')
  assert.equal(asked.at(-1)?.body.PositionTicks, 20 * TICKS)
  client.value = null
})

test('size choices name a season or album and count mixed downloads', () => {
  const show = { Id: 'one', Type: 'Episode', SeriesName: 'Homecoming' }, song = { Id: 'three', Type: 'Audio', Album: 'Bloom' }
  assert.equal(downloadName([show, { ...show, Id: 'two' }]), 'Homecoming')
  assert.equal(downloadName([song, { ...song, Id: 'four' }]), 'Bloom')
  assert.equal(downloadName([show, song]), '2 downloads')
  assert.equal(downloadName([movie, { ...movie, Id: 'other' }]), '2 movies')
})
