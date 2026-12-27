import { current, entries, own, serve, wait } from './setup'
import assert from 'node:assert/strict'
import { after, test } from 'node:test'
import * as accounts from '../src/state/accounts'
import { startApp } from '../src/state/app'
import { route, startRouter } from '../src/state/router'

globalThis.WebSocket = class { send() {} close() {} } as never
after(() => accounts.showSignIn())

test("after a reload on the sign-in page, the next person doesn't come in where the last one was", async () => {
  serve(({ path }) => (path === '/Users/Me' ? { Id: 'leo', Name: 'Leo', Policy: {} } : { Items: [] }))
  own.set('bloom.pages', 'ada')
  // Something lay over her page, such as a picture.
  history.replaceState({ bloom: true, at: 0, layer: 0, era: 0 }, '', '#/favorites')
  history.pushState({ bloom: true, at: 0, layer: 1, era: 0 }, '', '#/favorites')
  startRouter()
  startApp()
  assert.deepEqual(route.value, { page: 'favorites' })
  accounts.add({ User: { Id: 'leo', Name: 'Leo' }, AccessToken: 'token-l' } as never)
  assert.deepEqual(route.value, { page: 'home' })
  await wait(40)
  assert.equal(entries[current].hash, '#/')
})
