import { serve, wait } from './setup'
import assert from 'node:assert/strict'
import { test } from 'node:test'
import * as accounts from '../src/state/accounts'
import { placeIn, savedPlace, savePlace } from '../src/state/reading'

test('everyone who reads a book in the same browser has a place of their own', async () => {
  serve(() => new Response(null, { status: 204 }))
  const book = { Id: 'novel', Type: 'Book', UserData: { PlayedPercentage: 25 } }, signIn = async (Id: string) => { accounts.add({ User: { Id, Name: Id }, AccessToken: `token-${Id}` } as never); await wait(20) }
  await signIn('ada')
  savePlace(book, { share: 0.8, spot: '12' })
  await signIn('leo')
  assert.equal(placeIn(book), null)
  // Without one here, it's as far along as the server says.
  assert.equal(savedPlace(book), 0.25)
  savePlace(book, { share: 0.1, spot: '1' })
  await signIn('ada')
  assert.deepEqual(placeIn(book), { share: 0.8, spot: '12' })
})
