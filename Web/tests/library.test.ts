import { serve } from './setup'
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { Client } from '../src/api/client'
import { fetchLetters, fetchLibrary, isByFolder, lettersIn, libraryQuery, listKey, shuffleAgain, usualOptions, type LibraryQuery } from '../src/state/library'
import { PagedItems } from '../src/state/paged'

const client = new Client('t', 'u', 'd')
const movies = { Id: 'movies', Type: 'CollectionFolder', CollectionType: 'movies' }
const shuffled = <T,>(list: T[]) => [...list].map((one) => [Math.random(), one] as const).sort(([a], [b]) => a - b).map(([, one]) => one)

test('a list in random order has everything in it once, in every part', async () => {
  const all = Array.from({ length: 57 }, (_, i) => ({ Id: `film${i}`, Name: `Film ${i}` }))
  // Like the server, which shuffles anew each time.
  const asked = serve(({ query }) => { const ids = query.get('ids')?.split(','); return { Items: ids ? all.filter((one) => ids.includes(one.Id)) : shuffled(all), TotalRecordCount: all.length } })
  const one: LibraryQuery = { library: movies, options: { ...usualOptions(movies), sort: 'random' }, tab: 'Albums' }
  const parts = await Promise.all([0, 20, 40].map((start) => fetchLibrary(one, client, start, 20)))
  const names = parts.flatMap((part) => part.Items.map((film) => film.Name))
  assert.equal(new Set(names).size, 57)
  assert.ok(parts.every((part) => part.TotalRecordCount === 57))
  assert.deepEqual((await fetchLibrary(one, client, 20, 20)).Items.map((film) => film.Name), names.slice(20, 40))
  assert.equal(asked.filter(({ query }) => !query.has('ids')).length, 1)
  const before = listKey(one)
  shuffleAgain()
  assert.notEqual(listKey(one), before)
  assert.notDeepEqual((await fetchLibrary(one, client, 0, 57)).Items.map((film) => film.Name), names)
})
test('everyone has a random order of their own', async () => {
  // Someone else on the same browser doesn't see every film.
  const seen: Record<string, string[]> = { ada: ['one', 'two', 'three'], leo: ['two', 'four'] }
  serve(({ query }) => { const ids = query.get('ids')?.split(','), own = seen[query.get('userId')!].map((Id) => ({ Id, Name: Id })); return { Items: ids ? own.filter((one) => ids.includes(one.Id)) : own, TotalRecordCount: own.length } })
  const one: LibraryQuery = { library: movies, options: { ...usualOptions(movies), sort: 'random' }, tab: 'Albums' }
  for (const user of ['ada', 'leo', 'ada']) assert.deepEqual((await fetchLibrary(one, new Client('t', user, 'd'), 0, 20)).Items.map((film) => film.Name).sort(), [...seen[user]].sort())
})
test('other orders are left to the server', async () => {
  const asked = serve(() => ({ Items: [], TotalRecordCount: 0 }))
  await fetchLibrary({ library: movies, options: usualOptions(movies), tab: 'Albums' }, client, 40, 20)
  assert.deepEqual(['startIndex', 'limit', 'parentId'].map((name) => asked[0].query.get(name)), ['40', '20', 'movies'])
})
test('every genre of a big music library is there once', async () => {
  const all = Array.from({ length: 250 }, (_, i) => ({ Id: `genre${i}`, Name: `Genre ${i}` }))
  const asked = serve(({ path }) => (path === '/Genres' ? { Items: all } : { Items: [], TotalRecordCount: 0 }))
  const library = { Id: 'music', Type: 'CollectionFolder', CollectionType: 'music' }, one: LibraryQuery = { library, options: usualOptions(library), tab: 'Genres' }, list = new PagedItems()
  await list.reset(listKey(one), (start, limit) => fetchLibrary(one, client, start, limit))
  await list.needRest()
  assert.equal(list.count.value, 250)
  assert.deepEqual(list.loaded.map((genre) => genre.Id), all.map((genre) => genre.Id))
  assert.equal(asked.filter(({ path }) => path === '/Genres').length, 1)
  // A change on the server is seen once the list starts again.
  all.push({ Id: 'new', Name: 'New' })
  assert.equal((await fetchLibrary(one, client, 0, 100)).TotalRecordCount, 251)
})
test('a genre is one list from A to Z, and only folders come before the rest', () => {
  const genre = { Id: 'drama', Type: 'Genre', CollectionType: 'favorites' }, fixed = { genreIds: 'drama', recursive: true, includeItemTypes: 'Movie,Series' }, options = usualOptions(genre)
  const asked = libraryQuery({ library: genre, options, fixed, tab: 'Albums' }, 0, 100)
  assert.deepEqual([asked.sortBy, asked.recursive, asked.includeItemTypes], ['SortName', true, 'Movie,Series'])
  assert.equal(libraryQuery({ library: { Id: 'x', Type: 'CollectionFolder' }, options, tab: 'Albums' }, 0, 100).sortBy, 'IsFolder,SortName')
  const kinds = { movies: false, tvshows: false, music: false, books: true, homevideos: true, mixed: true }
  for (const [kind, isIt] of Object.entries(kinds)) assert.equal(isByFolder({ library: { Id: 'x', Type: 'CollectionFolder', CollectionType: kind === 'mixed' ? undefined : kind }, tab: 'Albums' }), isIt, kind)
})
test('the letters of a list that is all here are the ones the server would count', async () => {
  const names = ['1917', '9', 'Aliens', 'arrival', 'Dune', 'Éden', 'zodiac'].map((SortName, i) => ({ Id: String(i), SortName })), asked: LibraryQuery = { library: movies, options: usualOptions(movies), tab: 'Albums' }
  let open = 0, most = 0
  const sent = serve(async ({ query }) => {
    most = Math.max(most, ++open)
    await new Promise((resolve) => setTimeout(resolve, 1))
    open--
    return { Items: [], TotalRecordCount: names.filter((one) => one.SortName.toLowerCase() < query.get('nameLessThan')!.toLowerCase()).length }
  })
  const here = lettersIn(names)
  assert.deepEqual(here?.map((one) => `${one.letter}${one.index}`), ['#0', 'A2', 'D4', 'Z5'])
  assert.equal(sent.length, 0)
  assert.deepEqual(await fetchLetters(asked, client, names.length), here)
  assert.deepEqual([sent.length, most], [26, 2])
  // Nothing can be told without the names that the list goes by.
  assert.equal(lettersIn([...names, { Id: 'x' }]), null)
})

test('music and Live TV reopen on the right tab for this library and account', async () => {
  const { lastTab, LIVE_TABS, savedQuery, saveTab } = await import('../src/state/library')
  const { saveLibraryOptions } = await import('../src/state/preferences')
  const music = { Id: 'music', CollectionType: 'music' }
  const albums = savedQuery(music, 'ada')
  assert.equal(albums.tab, 'Albums')
  saveTab('ada/music', 'Songs')
  saveTab('ada/live', 'Scheduled')
  saveLibraryOptions('ada/music', { ...usualOptions(music), sort: 'played', descending: true, favorite: true })
  const songs = savedQuery(music, 'ada')
  assert.equal(songs.tab, 'Songs')
  assert.equal(songs.options.sort, 'played')
  assert.equal(songs.options.favorite, true)
  assert.notEqual(listKey(albums), listKey(songs))
  for (const from of [0, 100]) assert.equal(libraryQuery(songs, from, 100).includeItemTypes, 'Audio')
  assert.equal(savedQuery(music, 'bob').tab, 'Albums')
  assert.equal(savedQuery({ ...music, Id: 'other' }, 'ada').tab, 'Albums')
  assert.equal(lastTab('ada/live', LIVE_TABS), 'Scheduled')
  assert.equal(lastTab('bob/live', LIVE_TABS), 'On now')
  // An ID that was reassigned to a different library type doesn't leave it on a nonexistent tab.
  assert.equal(lastTab('ada/music', LIVE_TABS), 'On now')
})

test('a refresh updates shuffled membership without moving surviving titles out of order', async () => {
  const { store } = await import('../src/state/pages')
  shuffleAgain()
  let ids = ['a', 'b', 'c']
  serve(() => ({ Items: ids.map((Id) => ({ Id })) }))
  const one: LibraryQuery = { library: movies, options: { ...usualOptions(movies), sort: 'random' }, tab: 'Albums' }
  const order = async () => (await fetchLibrary(one, client, 0, 100)).Items.map((item) => item.Id)
  assert.deepEqual(await order(), ids)
  ids = ['d', 'c', 'a']
  store.expire()
  assert.deepEqual(await order(), ['a', 'c', 'd'])
})

test('missing letter counts leave the rest available and do not search outside a folder', async () => {
  const library = { Id: 'folder', Type: 'Folder' }
  const calls = serve(({ query }) => {
    const letter = query.get('nameLessThan')!
    if (!letter) return { Items: [], TotalRecordCount: 0 }
    if (letter === 'B') return new Response(null, { status: 503 })
    return { Items: [], TotalRecordCount: letter.charCodeAt(0) - 64 }
  })
  let found: string[] = []
  await assert.rejects(fetchLetters({ library, options: usualOptions(library), tab: 'Albums' }, client, 100, (letters) => { found = letters.map((one) => one.letter) }))
  assert.ok(found.includes('A') && !found.includes('B') && found.includes('Z'))
  assert.equal(calls.length, 27)
  assert.ok(calls.every(({ query }) => query.get('parentId') === 'folder' && !query.has('recursive')))
})

test('folder letter jumps land on the first matching row when files follow folders', async () => {
  const rows = ['B', 'Y', 'A', 'B', 'C'].map((Name, index) => ({ Id: String(index), Name, Type: index < 2 ? 'Folder' : 'Book' }))
  const library = { Id: 'folder', Type: 'Folder' }
  serve(({ query }) => {
    const letter = query.get('nameLessThan'), folders = query.get('filters') === 'IsFolder'
    return { Items: [], TotalRecordCount: rows.filter((row) => (row.Type === 'Folder') === folders && (!letter || row.Name < letter)).length }
  })
  assert.deepEqual(await fetchLetters({ library, options: usualOptions(library), tab: 'Albums' }, client, rows.length), lettersIn(rows, true))
  assert.deepEqual(lettersIn(rows, true)?.map(({ letter, index }) => letter + index), ['A2', 'B0', 'C4', 'Y1'])
})
