import { current, entries, own, serve, wait } from './setup'
import assert from 'node:assert/strict'
import { after, test } from 'node:test'
import * as accounts from '../src/state/accounts'
import { startApp } from '../src/state/app'
import { route, startRouter } from '../src/state/router'

globalThis.WebSocket = class { send() {} close() {} } as never
after(() => accounts.showSignIn())

test('a link leads to its page, whoever was in this tab before', async () => {
  const id = '0123456789abcdef0123456789abcdef'
  serve(({ path }) => (path === '/Users/Me' ? { Id: 'leo', Name: 'Leo', Policy: {} } : { Items: [] }))
  own.set('bloom.pages', 'ada')
  entries[0].hash = `#/title/${id}`
  startRouter()
  startApp()
  accounts.add({ User: { Id: 'leo', Name: 'Leo' }, AccessToken: 'token-l' } as never)
  await wait(40)
  assert.deepEqual([route.value, entries[current].hash], [{ page: 'title', id }, `#/title/${id}`])
})
