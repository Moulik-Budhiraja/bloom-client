import { wait } from './setup'
import assert from 'node:assert/strict'
import { beforeEach, test } from 'node:test'
import type { Client } from '../src/api/client'
import type { Item, PlaybackInfo } from '../src/api/types'
import type { Film } from '../src/player/film'
import { Readiness, type Way } from '../src/player/ready'

const owner = {} as Client, item = (Id: string, at = 0): Item => ({ Id, Type: 'Movie', UserData: { PlaybackPositionTicks: at * 1e7 } }) as Item
let asked: string[], open: Set<string>, key: string, info: PlaybackInfo | null, intros: Item[] | null, readiness: Readiness
class Reel {
  on = { failed: (_reason: string, _isGone: boolean) => {} }
  ready = Promise.resolve()
  begun: number | null = null
  constructor(readonly way: Way) { open.add(way.url) }
  begin(at: number) { this.begun = at }
  close() { open.delete(this.way.url) }
}
const way = (url: string, more = {}): Way => ({ url, sound: 1, start: 0, most: 8, ...more })
beforeEach(() => {
  asked = []; open = new Set(); key = ''; info = { MediaSources: [{ Id: '1' }] } as PlaybackInfo; intros = null
  readiness = new Readiness({
    key: () => key,
    ask: (owner, { Id }) => { asked.push(Id); return { owner, queue: Promise.resolve(null), intros: intros && Promise.resolve(intros), full: Promise.resolve(null), info: Promise.resolve(info) } },
    way: (_, { Id }) => way(Id),
    open: (made) => new Reel(made) as unknown as Film,
  })
})

test('something is only looked up once, and handed over once', async () => {
  readiness.prepare(owner, item('a'), false)
  await readiness.prepare(owner, item('a'), true)
  assert.deepEqual(asked, ['a'])
  assert.deepEqual(readiness.state(owner, item('a')), { isKnown: true, isOpen: true })
  const ready = readiness.take(owner, item('a'))!, film = ready.film(way('a', { start: 30 })) as unknown as Reel
  assert.equal(film.begun, 30)
  ready.drop()
  assert.ok(open.has('a'), 'a film that was taken stays open')
  assert.equal(readiness.take(owner, item('a')), undefined)
})
test('only the likeliest film is open', async () => {
  await readiness.prepare(owner, item('a'), true)
  await readiness.prepare(owner, item('b'), true)
  assert.deepEqual([...open], ['b'])
  assert.ok(readiness.state(owner, item('a')).isKnown)
  readiness.close()
  assert.equal(open.size, 0)
  assert.ok(readiness.state(owner, item('b')).isKnown)
})
test('a film that was let go while it was still being looked up stays closed', async () => {
  const job = readiness.prepare(owner, item('a'), true)
  readiness.close()
  await job
  assert.equal(open.size, 0)
})
test('what was made ready for something else is of no use', async () => {
  await readiness.prepare(owner, item('a'), true)
  // Someone chose another sound, so it has to be read anew.
  const ready = readiness.take(owner, item('a'))!
  assert.equal(ready.film(way('a', { sound: 2 })), null)
  assert.equal(open.size, 0)
  await readiness.prepare(owner, item('b'), true)
  assert.equal(readiness.take({} as Client, item('b')), undefined, 'another person')
  assert.equal(readiness.take(owner, item('b', 300)), undefined, 'another place')
  key = 'other settings'
  assert.equal(readiness.take(owner, item('b')), undefined)
})
test('what nobody took is let go', async () => {
  await readiness.prepare(owner, item('a'), true)
  readiness.take(owner, item('a'))!.drop()
  assert.equal(open.size, 0)
})
test('an answer that never came is asked for again', async () => {
  info = null
  await readiness.prepare(owner, item('a'), true)
  await wait()
  assert.equal(readiness.state(owner, item('a')).isKnown, false)
  readiness.prepare(owner, item('a'), false)
  assert.deepEqual(asked, ['a', 'a'])
})
test('a film with a trailer before it waits', async () => {
  intros = [item('trailer')]
  await readiness.prepare(owner, item('a'), true)
  assert.equal(open.size, 0)
})
test('it only remembers a few', async () => {
  for (let i = 0; i < 12; i++) await readiness.prepare(owner, item(`${i}`), i === 0)
  assert.equal(Array.from({ length: 12 }, (_, i) => i).filter((i) => readiness.state(owner, item(`${i}`)).isKnown).length, 8)
  readiness.forget(({ item }) => item.Id === '11')
  assert.equal(readiness.state(owner, item('11')).isKnown, false)
  assert.equal(readiness.state(owner, item('10')).isKnown, true)
})
test('a pre-opened partial item still matches once its saved place arrives', async () => {
  const partial = { Id: 'p1', Type: 'Movie' } as Item
  const full = item('p1', 120)
  let resolveFull = (_: Item | null) => {}
  const pending = new Promise<Item | null>((resolve) => { resolveFull = resolve })
  const r = new Readiness({
    key: () => '',
    ask: (o) => ({ owner: o, queue: Promise.resolve(null), intros: null, full: pending, info: Promise.resolve(info) }),
    way: (_, { Id }, detail) => way(Id, { start: detail?.UserData?.PlaybackPositionTicks ? detail.UserData.PlaybackPositionTicks / 1e7 : 0 }),
    open: (made) => new Reel(made) as unknown as Film,
  })
  const job = r.prepare(owner, partial, true)
  // While full is still in flight, a card with UserData matches the partial entry.
  assert.equal(r.state(owner, full).isKnown, true)
  resolveFull(full)
  await job
  // Once full resolves to 120s, matching against 120s succeeds and 300s is rejected.
  assert.equal(r.state(owner, full).isOpen, true)
  assert.equal(r.state(owner, item('p1', 300)).isKnown, false)
})
test('a slow item detail response does not stall pre-opening when UserData is already known', async () => {
  let resolveFull = (_: Item | null) => {}
  const slow = new Promise<Item | null>((resolve) => { resolveFull = resolve })
  const r = new Readiness({
    key: () => '',
    ask: (o) => ({ owner: o, queue: Promise.resolve(null), intros: null, full: slow, info: Promise.resolve(info) }),
    way: (_, { Id }) => way(Id),
    open: (made) => new Reel(made) as unknown as Film,
  })
  const began = performance.now()
  await r.prepare(owner, item('fast', 0), true)
  const elapsed = performance.now() - began
  assert.ok(elapsed < 250, `expected < 250ms, got ${elapsed.toFixed(1)}ms`)
  assert.equal(r.state(owner, item('fast', 0)).isOpen, true)
  resolveFull(null)
})
