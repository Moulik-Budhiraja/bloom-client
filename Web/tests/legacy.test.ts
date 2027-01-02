import { serve } from './setup'
import assert from 'node:assert/strict'
import { afterEach, test } from 'node:test'
import { Client } from '../src/api/client'
import { bif } from '../src/player/previews'
import { client } from '../src/state/accounts'
import { dismissNotice, notice, withdrawing } from '../src/state/app'

afterEach(() => { client.value = null; dismissNotice() })

test('removing a title on 10.8 clears all its editions and Undo restores each to its own position', async () => {
  const owner = client.value = new Client('token', 'ada')
  owner.serverVersion = '10.8.13'
  const film = { Id: 'original', Type: 'Movie', Name: 'Echo', ProductionYear: 2000, ProviderIds: { Tmdb: '1' }, UserData: { PlaybackPositionTicks: 1234 } }
  const edition = { ...film, Id: 'alternate', UserData: { PlaybackPositionTicks: 5678 } }
  const asked = serve(({ path }) => path.endsWith('/Resume') ? { Items: [
    film, edition, { ...film, Id: 'unrelated', ProviderIds: { Tmdb: '2' } }, { ...film, Id: 'remake', ProductionYear: 2020 },
  ] } : {})
  withdrawing(film, 'Continue watching')[0].run!()
  await notice.value!.answers[0].run()
  assert.deepEqual(asked.filter((one) => one.method === 'DELETE').map((one) => [one.path, one.query.get('positionTicks')]), [
    ['/Users/ada/PlayingItems/original', '0'], ['/Users/ada/PlayingItems/alternate', '0'],
    ['/Users/ada/PlayingItems/original', '1234'], ['/Users/ada/PlayingItems/alternate', '5678'],
  ])
})

test('a failed edit on the second edition puts the first back', async () => {
  const owner = client.value = new Client('token', 'ada')
  owner.serverVersion = '10.8'
  const episode = { Id: 'one', Type: 'Episode', SeriesId: 'show', IndexNumber: 1, ParentIndexNumber: 1, UserData: { PlaybackPositionTicks: 123 } }
  const asked = serve(({ path }) => path.endsWith('/Resume') ? { Items: [{ ...episode, Id: 'two' }] }
    : path.endsWith('/two') ? new Response(null, { status: 500 }) : {})
  withdrawing(episode, 'Continue watching')[0].run!()
  await notice.value!.answers[0].run()
  assert.deepEqual(asked.filter((one) => one.method === 'DELETE').map((one) => one.query.get('positionTicks')), ['0', '0', '123'])
})

test('Jellyscrub reads the matching frame and safely rejects an incomplete index or a broken image offset', async () => {
  const buffer = new ArrayBuffer(93), view = new DataView(buffer)
  view.setUint32(0, 0x89424946)
  for (const [offset, word] of [[12, 2], [16, 5000], [68, 88], [76, 91], [84, 93]]) view.setUint32(offset, word, true)
  assert.equal(bif(buffer.slice(0, 83)), null)
  const image = bif(buffer)!
  assert.equal(image(4.99)?.size, 3)
  assert.equal(image(5)?.size, 2)
  assert.equal(image(999)?.size, 2)
  view.setUint32(76, 150, true)
  assert.equal(image(4), null)
  assert.equal(image(7), null)
})
