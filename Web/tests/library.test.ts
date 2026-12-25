import { serve } from './setup'
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { Client } from '../src/api/client'
import { fetchLibrary, listKey, shuffleAgain, usualOptions, type LibraryQuery } from '../src/state/library'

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
