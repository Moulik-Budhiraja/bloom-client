import './setup'
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { Client } from '../src/api/client'
import { choosePlayer, offerExternal } from '../src/player/external'
import { client } from '../src/state/accounts'
import { notice } from '../src/state/app'

test('an external player only gets a link after a local confirmation by the same account', () => {
  const sent: string[] = []
  Object.assign(location, { assign: (url: string) => sent.push(url) })
  client.value = new Client('local-token', 'one')
  const film = { Id: 'abc', Type: 'Movie' }, play = () => {}
  assert.equal(offerExternal(film, undefined, play), false)
  choosePlayer('IINA')
  assert.equal(offerExternal({ Id: 'channel', Type: 'TvChannel' }, undefined, play), false)
  assert.equal(offerExternal({ Id: 'song', Type: 'Audio' }, undefined, play), false)
  assert.equal(offerExternal(film, 'HD', play), true)
  assert.equal(sent.length, 0)
  client.value = new Client('other-token', 'two')
  notice.value!.answers[0].run()
  assert.equal(sent.length, 0)
  let fallback = false
  offerExternal(film, 'HD', () => { fallback = true })
  notice.value!.answers[0].run()
  assert.equal(sent.length, 1)
  const target = new URL(sent[0])
  assert.equal(target.protocol, 'iina:')
  assert.equal(target.searchParams.size, 1)
  const stream = new URL(target.searchParams.get('url')!)
  assert.equal(stream.origin, location.origin)
  assert.equal(stream.searchParams.get('ApiKey'), 'other-token')
  assert.equal(stream.searchParams.get('mediaSourceId'), 'HD')
  notice.value!.answers[0].run()
  assert.equal(fallback, true)
  choosePlayer('Bloom')
})
