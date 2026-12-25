import { serve } from './setup'
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { Client } from '../src/api/client'
import type { Item } from '../src/api/types'
import { build, contents, sent, withoutCopies } from '../src/player/queue'

const episode = (season: number, number: number, more: Partial<Item> = {}): Item => ({ Id: `s${season}e${number}`, Name: `Episode ${number}`, Type: 'Episode', SeriesId: 'show', ParentIndexNumber: season, IndexNumber: number, ...more })
const client = new Client('t', 'u', 'd')
/** A server with one show on it. */
const show = (episodes: Item[], next?: Item) => serve(({ path }) => (path.endsWith('/Episodes') ? { Items: episodes } : path.includes('NextUp') ? { Items: next ? [next] : [] } : undefined))
const names = ({ items, start }: { items: Item[]; start: number }) => [items.map((one) => one.Id).join(' '), start]
const series: Item = { Id: 'show', Name: 'Show', Type: 'Series', IsFolder: true }

test('an episode brings the rest of its show, without specials and those that are missing', async () => {
  show([episode(0, 1), episode(1, 1), episode(1, 2), episode(1, 3, { LocationType: 'Virtual' }), episode(2, 1)])
  assert.deepEqual(names(await build(client, episode(1, 2))), ['s1e1 s1e2 s2e1', 1])
  assert.deepEqual(names(await build(client, episode(0, 1))), ['s0e1 s1e1 s1e2 s2e1', 0])
})
test('a show goes on where it was left, then with what comes next, then with the first that was not seen', async () => {
  const seen = { UserData: { Played: true } }, all = [episode(1, 1, seen), episode(1, 2), episode(1, 3)]
  show([all[0], all[1], episode(1, 3, { UserData: { PlaybackPositionTicks: 50_000_000 } })])
  assert.deepEqual(names(await build(client, series)), ['s1e1 s1e2 s1e3', 2])
  show(all, all[2])
  assert.deepEqual(names(await build(client, series)), ['s1e1 s1e2 s1e3', 2])
  show(all)
  assert.deepEqual(names(await build(client, series)), ['s1e1 s1e2 s1e3', 1])
  show(all.map((one) => ({ ...one, ...seen })))
  assert.deepEqual(names(await build(client, series)), ['s1e1 s1e2 s1e3', 0])
})
test('an episode still plays when the server says nothing about its show', async () => {
  serve(() => new Response(null, { status: 500 }))
  assert.deepEqual(names(await build(client, episode(1, 2))), ['s1e2', 0])
})
test('an episode that is there twice plays once, in the copy that was started', () => {
  const small = (n: number) => episode(1, n, { Id: `small${n}` }), large = (n: number) => episode(1, n, { Id: `large${n}` })
  const all = [small(1), large(1), small(2), large(2), small(3)]
  assert.deepEqual(names(withoutCopies(all, 1)), ['large1 large2 small3', 0])
  assert.deepEqual(names(withoutCopies(all, 2)), ['small1 small2 small3', 1])
  assert.deepEqual(names(sent(all, 3)), ['large1 large2 small3', 1])
  // A mixed list is left as it is.
  assert.equal(sent([small(1), { Id: 'film', Type: 'Movie' }, small(1)], 0).items.length, 3)
})
test('pictures and books are in a folder, but not in the queue', async () => {
  const inside = [{ Id: 'sea', Type: 'Photo' }, { Id: 'novel', Type: 'Book' }, { Id: 'clip', Type: 'Video' }, { Id: 'told', Type: 'AudioBook' }, { Id: 'lost', Type: 'Video', LocationType: 'Virtual' }]
  serve(() => ({ Items: inside }))
  for (const Type of ['PhotoAlbum', 'BoxSet']) assert.deepEqual((await build(client, { Id: 'all', Type, IsFolder: true })).items.map((one) => one.Id).slice(0, 2), ['clip', 'told'])
  assert.deepEqual((await contents(client, { Id: 'all', Type: 'PhotoAlbum', IsFolder: true })).map((one) => one.Id), ['sea', 'novel', 'clip', 'told'])
})
