import { serve, wait } from './setup'
import assert from 'node:assert/strict'
import { test } from 'node:test'
import type { Item } from '../src/api/types'
import { playback } from '../src/player/playback'
import * as accounts from '../src/state/accounts'
import { book, closePhoto, photo, playAll, playFound, startFrom } from '../src/state/app'
import { startRouter } from '../src/state/router'

const items = [{ Id: 'sea', Type: 'Photo' }, { Id: 'hill', Type: 'Photo' }, { Id: 'novel', Type: 'Book' }, { Id: 'song', Type: 'Audio' }, { Id: 'tune', Type: 'Audio' }] as Item[]
test('pictures and books that another device sends open in their viewers', async () => {
  const asked = serve((one) => (one.path.endsWith('/Items') ? { Items: items.filter((it) => one.query.get('ids')?.split(',').includes(it.Id)) } : one.path.endsWith('/PlaybackInfo') ? { MediaSources: [{ Id: 'x', Container: 'mp3', SupportsDirectPlay: true }] } : new Response(null, { status: 204 })))
  startRouter()
  accounts.add({ User: { Id: 'ada', Name: 'Ada' }, AccessToken: 'token-a' } as never)
  await wait(20)
  await startFrom({ ItemIds: ['sea', 'hill'], StartIndex: 1, PlayCommand: 'PlayNow' })
  await wait(20)
  assert.deepEqual([photo.value?.items.map((one) => one.Id), photo.value?.index], [['sea', 'hill'], 1])
  closePhoto()
  await wait(20)
  await startFrom({ ItemIds: ['novel'], PlayCommand: 'PlayNow' })
  await wait(20)
  assert.equal(book.value?.Id, 'novel')
  await startFrom({ ItemIds: ['sea'], PlayCommand: 'PlayNext' })
  await wait(20)
  assert.equal(playback.isActive.value, false)
  assert.equal(asked.filter((one) => one.path.endsWith('/PlaybackInfo')).length, 0)
  // Everything else still plays, from the one that was chosen.
  await startFrom({ ItemIds: ['sea', 'song', 'tune'], StartIndex: 2, PlayCommand: 'PlayNow' })
  await wait(20)
  assert.deepEqual([playback.queue.value.map((one) => one.item.Id), playback.index.value, book.value], [['song', 'tune'], 1, null])
  playback.stop()
})
test('of two things that are sent, the last one plays', async () => {
  serve((one) => (one.path.endsWith('/Items') ? { Items: items.filter((it) => one.query.get('ids')?.split(',').includes(it.Id)) } : one.path.endsWith('/PlaybackInfo') ? { MediaSources: [{ Id: 'x', Container: 'mp3', SupportsDirectPlay: true }] } : new Response(null, { status: 204 })))
  const answer = globalThis.fetch
  globalThis.fetch = (async (...all: Parameters<typeof fetch>) => { if (String(all[0]).includes('ids=song')) await wait(40); return answer(...all) }) as typeof fetch
  const first = startFrom({ ItemIds: ['song'], PlayCommand: 'PlayNow' })
  await startFrom({ ItemIds: ['tune'], PlayCommand: 'PlayNow' })
  await first
  await wait(20)
  assert.deepEqual(playback.queue.value.map((one) => one.item.Id), ['tune'])
  // The same when something is pressed here while the server is still looking.
  const found = playFound(answer('/x').then(() => wait(40)).then(() => [items[3]]))
  playAll([items[4]])
  await found
  assert.deepEqual(playback.queue.value.map((one) => one.item.Id), ['tune'])
  playback.stop()
})
