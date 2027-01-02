import { serve, wait } from './setup'
import assert from 'node:assert/strict'
import { after, test } from 'node:test'
import { Client } from '../src/api/client'
import type { Item } from '../src/api/types'
import * as accounts from '../src/state/accounts'
import { photo, playFrom, showPhoto } from '../src/state/app'
import { playback } from '../src/player/playback'
import { sync } from '../src/player/syncplay'
import { fetchLibrary, usualOptions, type LibraryQuery } from '../src/state/library'
import { PagedItems } from '../src/state/paged'
import { store } from '../src/state/pages'
import { startRouter } from '../src/state/router'

/** A list on the server, and which parts of it were asked for. */
function longList(name: string, count: number, more: Partial<Item> = {}) {
  const parts: [number, number][] = [], all = Array.from({ length: count }, (_, i) => ({ Id: `${name}${i}`, Name: `${name} ${i}`, ...more }) as Item)
  return { all, parts, fetch: async (start: number, limit: number) => { parts.push([start, limit]); await wait(1); return { Items: all.slice(start, start + limit), TotalRecordCount: count } } }
}

after(() => { playback.stop(); sync.reset() })
/** Waits for something to be so, however busy the computer is. */
async function until(isSo: () => unknown) { for (let i = 0; i < 400 && !isSo(); i++) await wait(5) }

/** Keeps the first answer back until it's let go. */
function holding(fetch: (start: number, limit: number) => Promise<{ Items: Item[]; TotalRecordCount: number }>) {
  let letGo = () => {}
  const held = new Promise<void>((done) => { letGo = done })
  let isFirst = true
  return { letGo: () => letGo(), fetch: async (start: number, limit: number) => { if (isFirst) { isFirst = false; await held } return fetch(start, limit) } }
}

test("another order brings in what's on the screen, without anyone scrolling", async () => {
  const list = new PagedItems(), first = longList('old', 3000), second = longList('new', 3000)
  await list.reset('old', first.fetch)
  list.see(1480, 1530)
  await until(() => list.items.value[1525])
  assert.equal(list.items.value[1525].Id, 'old1525')
  await list.reset('new', second.fetch)
  await until(() => list.items.value[1480] && list.items.value[1525])
  assert.deepEqual([list.items.value[0].Id, list.items.value[1480].Id, list.items.value[1525].Id], ['new0', 'new1480', 'new1525'])
  assert.deepEqual(second.parts, [[0, 100], [1400, 100], [1500, 100]])
})
test("a change on the server also brings in what's on the screen anew", async () => {
  const list = new PagedItems(), one = longList('one', 3000)
  await list.reset('one', one.fetch)
  list.see(1500, 1530)
  await until(() => list.items.value[1510])
  one.all[1510] = { Id: 'other', Name: 'Other' }
  store.expire()
  await list.reset('one', one.fetch)
  await until(() => list.items.value[1510].Id === 'other')
  assert.equal(list.items.value[1510].Id, 'other')
})
test('a list that was seen before is there from the first moment on, and is brought up to date after that', async () => {
  const long = longList('seen', 300), before = new PagedItems()
  await before.reset('seen', long.fetch)
  const list = new PagedItems('seen')
  assert.deepEqual([list.count.value, list.items.value[99].Id, list.isFor('seen'), list.isWhole], [300, 'seen99', true, false])
  store.expire()
  long.all[3] = { Id: 'other', Name: 'Other' }
  await list.reset('seen', long.fetch)
  assert.equal(list.items.value[3].Id, 'other')
  await list.needRest()
  assert.ok(list.isWhole)
  assert.equal(new PagedItems('never seen').count.value, null)
})
test('all of a long list is there in its order, and is asked for once', async () => {
  const list = new PagedItems(), long = longList('long', 2500)
  await list.reset('long', long.fetch)
  await list.need(1700)
  assert.equal(list.loaded.length, 200)
  const [found, again] = await Promise.all([list.all(), list.all()])
  assert.deepEqual(found.map((one) => one.Id), long.all.map((one) => one.Id))
  assert.equal(again, found)
  assert.deepEqual((await list.all()).length, 2500)
  assert.deepEqual(long.parts, [[0, 100], [1700, 100], [0, 1000], [1000, 1000], [2000, 1000]])
})
test("until another order is there, the list on the screen is still the one before", async () => {
  const list = new PagedItems(), first = longList('here', 3000), second = longList('there', 3000)
  await list.reset('here', first.fetch)
  const late = holding(second.fetch), asked = list.reset('there', late.fetch)
  list.see(500, 530)
  const all = list.all()
  await until(() => list.items.value[520])
  assert.equal(list.items.value[520].Id, 'here520')
  assert.deepEqual((await all).map((one) => one.Id), first.all.map((one) => one.Id))
  late.letGo()
  await asked
  await until(() => list.items.value[520])
  assert.deepEqual([list.items.value[0].Id, list.items.value[520].Id, list.loaded.length], ['there0', 'there520', 200])
  assert.deepEqual((await list.all()).map((one) => one.Id), second.all.map((one) => one.Id))
})
test("what was scrolled to while the first page is asked for again isn't lost when the list has grown", async () => {
  const list = new PagedItems(), few = longList('grown', 2500), more = longList('grown', 2600)
  await list.reset('grown', few.fetch)
  store.expire()
  const late = holding(more.fetch), asked = list.reset('grown', late.fetch)
  list.see(1200, 1230)
  await wait(20)
  late.letGo()
  await asked
  await until(() => list.items.value[1220])
  assert.deepEqual([list.count.value, list.items.value[1220]?.Id], [2600, 'grown1220'])
})
test("all of a list is found out while the page has gone on to another", async () => {
  const list = new PagedItems(), first = longList('before', 1500), second = longList('after', 120)
  await list.reset('before', first.fetch)
  const all = list.all()
  await list.reset('after', second.fetch)
  assert.deepEqual((await all).map((one) => one.Id), first.all.map((one) => one.Id))
  await list.needRest()
  assert.deepEqual(list.loaded.map((one) => one.Id), second.all.map((one) => one.Id))
})
test("a list that couldn't be fetched is asked for again the next time", async () => {
  const list = new PagedItems(), long = longList('weak', 300)
  let fails = false
  await list.reset('weak', (start, limit) => (fails ? Promise.reject(new Error('no')) : long.fetch(start, limit)))
  fails = true
  await assert.rejects(list.all())
  fails = false
  assert.equal((await list.all()).length, 300)
})
test('a long list in random order is asked for in parts that fit an address', async () => {
  const music = { Id: 'music', Type: 'CollectionFolder', CollectionType: 'music' }, songs = Array.from({ length: 730 }, (_, i) => ({ Id: `song${i}` }))
  const asked = serve(({ query }) => { const ids = query.get('ids')?.split(','); return { Items: ids ? songs.filter((one) => ids.includes(one.Id)) : [...songs].reverse(), TotalRecordCount: songs.length } })
  const one: LibraryQuery = { library: music, options: { ...usualOptions(music), sort: 'random' }, tab: 'Songs' }
  const found = await fetchLibrary(one, new Client('t', 'u', 'd'), 0, 730)
  assert.deepEqual(found.Items.map((song) => song.Id), [...songs].reverse().map((song) => song.Id))
  assert.ok(asked.every(({ query }) => (query.get('ids')?.split(',').length ?? 0) <= 100))
})

const ids = () => playback.queue.value.map((one) => one.item.Id), isWhole = () => ids().length > 2000
test('a song plays at once, and the whole list comes in around it', async () => {
  const asked = serve((one) => (one.path.endsWith('/PlaybackInfo') ? { MediaSources: [{ Id: 'x', Container: 'mp3', SupportsDirectPlay: true }] } : new Response(null, { status: 204 })))
  startRouter()
  accounts.add({ User: { Id: 'ada', Name: 'Ada' }, AccessToken: 'token-a' } as never)
  await wait(20)
  const songs = longList('song', 2400, { Type: 'Audio' })
  songs.all[0] = { Id: 'folder', Name: 'Folder', Type: 'Folder' }
  const make = async () => { const list = new PagedItems(); await list.reset('songs', songs.fetch); await list.need(2000); return list }
  let list = await make()
  playFrom(list.items.value[3], list)
  playFrom(list.items.value[2050], list)
  // Only what's there without a gap, so that nothing is left out between two songs.
  assert.deepEqual([ids().length, ids()[0], playback.item.value?.Id], [100, 'song2000', 'song2050'])
  const first = playback.entry.value
  await until(isWhole)
  assert.deepEqual([ids().length, playback.entry.value, ids()[playback.index.value + 1], ids()[playback.index.value - 1]], [2399, first, 'song2051', 'song2049'])
  await until(() => asked.some((one) => one.path.endsWith('song2050/PlaybackInfo')))
  assert.equal(asked.filter((one) => one.path.endsWith('song2050/PlaybackInfo')).length, 1)

  // Whatever is done to the queue before the rest is there stays as it is.
  list = await make()
  playFrom(list.items.value[2050], list)
  playback.playNext([{ Id: 'extra', Type: 'Audio' }])
  playback.remove(playback.queue.value[playback.index.value + 2].key)
  await until(isWhole)
  assert.deepEqual([ids().length, ids().slice(playback.index.value, playback.index.value + 3)], [2399, ['song2050', 'extra', 'song2052']])
  list = await make()
  playFrom(list.items.value[2050], list)
  playback.toggleShuffle()
  await until(isWhole)
  assert.deepEqual([new Set(ids()).size, playback.index.value, ids()[0]], [2399, 0, 'song2050'])
  assert.notDeepEqual(ids().slice(1, 100).map((id) => Math.floor(Number(id.slice(4)) / 100)), Array(99).fill(20))
  playback.toggleShuffle()
  assert.deepEqual(ids(), songs.all.slice(1).map((one) => one.Id))
  list = await make()
  playFrom(list.items.value[2050], list)
  playback.clearUpcoming()
  await list.all()
  await wait()
  assert.equal(ids().at(-1), 'song2050')
  list = await make()
  playFrom(list.items.value[2050], list)
  playback.stop()
  await list.all()
  await wait()
  assert.deepEqual(ids(), [])
})
test('the rest of a folder comes in around the photo that is open', async () => {
  const list = new PagedItems(), photos = longList('photo', 350, { Type: 'Photo' })
  await list.reset('photos', photos.fetch)
  await list.need(200)
  showPhoto(list.loaded, list.items.value[205], list.all())
  assert.deepEqual([photo.value?.items.length, photo.value?.index], [200, 105])
  await until(() => photo.value!.items.length > 200)
  assert.deepEqual([photo.value?.items.length, photo.value?.index], [350, 205])
})
test('a group gets the part of a long list that is near', async () => {
  const asked = serve(() => new Response(null, { status: 204 })), list = new PagedItems(), songs = longList('tune', 2400, { Type: 'Audio' })
  await list.reset('tunes', songs.fetch)
  await list.need(2000)
  sync.handle({ type: 'SyncPlayGroupUpdate', data: { Type: 'GroupJoined', Data: { GroupName: 'Group', Participants: ['Ada', 'Leo'] } } } as never)
  await playFrom(list.items.value[2003], list)
  const { PlayingQueue: sent, PlayingItemPosition: at } = asked.find((one) => one.path.endsWith('/SetNewQueue'))!.body
  assert.deepEqual([sent.length, sent[0], sent[at], sent.at(-1)], [300, 'tune1953', 'tune2003', 'tune2252'])
  assert.deepEqual(songs.parts, [[0, 100], [2000, 100], [1900, 100], [2100, 100], [2200, 100]])
  asked.length = 0
  await playFrom(list.items.value[2], list)
  const start = asked.find((one) => one.path.endsWith('/SetNewQueue'))!.body
  assert.deepEqual([start.PlayingQueue[0], start.PlayingItemPosition], ['tune0', 2])
  sync.reset()
})

test('prefetch stops after a missing page or leaving the library, and scrolling can resume it', async () => {
  const list = new PagedItems(), long = longList('prefetch', 300)
  let attempts = 0
  await list.reset('prefetch', (start, limit) => {
    if (start && !attempts++) return Promise.reject(new Error('offline'))
    return long.fetch(start, limit)
  })
  await list.needRest()
  assert.equal(attempts, 1)
  await list.needRest(() => true)
  assert.equal(attempts, 1)
  await list.needRest()
  assert.deepEqual(list.loaded, long.all)
})

test('moving a title across pages does not leave two copies in a refreshed queue', async () => {
  const list = new PagedItems(), long = longList('shifted', 200)
  await list.reset('shifted', long.fetch)
  await list.needRest()
  long.all.unshift(long.all.pop()!)
  store.expire()
  await list.reset('shifted', long.fetch)
  assert.equal(list.isWhole, false)
  assert.deepEqual(await list.all(), long.all)
})
