import { serve } from './setup'
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { Client, ServerError, withQuery } from '../src/api/client'

test('after signing in only the token says who and what this is', async () => {
  // A browser can't name the device when it opens the live connection. If other requests did, the server would keep two sessions, and remote control and SyncPlay would go to the wrong one.
  const asked = serve(() => ({ Id: 'u' }))
  await new Client('secret', 'u', 'device').me()
  assert.equal(asked[0].headers.Authorization, 'MediaBrowser Token="secret"')
})
test('signing in names the app and a device of its own', async () => {
  const asked = serve(() => ({ AccessToken: 'x' }))
  await new Client().signIn('ada', 'pass')
  assert.match(asked[0].headers.Authorization, /^MediaBrowser Client="Bloom", Device="[^"]+", DeviceId="[^"]+-bloom", Version="[^"]+"$/)
  assert.deepEqual(asked[0].body, { Username: 'ada', Pw: 'pass' })
})
test('errors say what happened in words', async () => {
  const say = async (response: Response) => { serve(() => response); return new Client('t', 'u', 'd').me().then(() => assert.fail(), (error) => { assert.ok(error instanceof ServerError); return [error.kind, error.message] }) }
  assert.deepEqual(await say(new Response(null, { status: 401 })), ['unauthorized', 'Your sign-in has expired.'])
  assert.deepEqual(await say(new Response('<html>Bad gateway</html>', { status: 502 })), ['unreachable', "Can't reach the server."])
  assert.deepEqual(await say(new Response('<html></html>', { status: 200 })), ['badReply', "The server sent a reply Bloom can't read."])
  assert.deepEqual(await say(new Response('<b>no</b>', { status: 500, headers: { 'Content-Type': 'text/html' } })), ['refused', 'The server returned error 500.'])
})
test('addresses are put together safely', () => {
  assert.equal(withQuery('/a', { one: 'x&y=z', two: null, three: undefined, four: 0, five: false }), '/a?one=x%26y%3Dz&four=0&five=false')
  assert.equal(withQuery('/a?b=1', { c: 2 }), '/a?b=1&c=2')
})
test('someone is told when a sign-in that worked before is refused', async () => {
  const refused: Client[] = [], mine = new Client('t', 'u', 'd')
  Client.onRefused = (one) => { refused.push(one) }
  serve(({ path }) => new Response('{}', { status: path === '/Users/Me' ? 401 : 200 }))
  await mine.me().catch(() => {})
  assert.deepEqual(refused, [mine])
  // Someone who isn't signed in yet only got the password wrong.
  serve(() => new Response(null, { status: 401 }))
  await new Client().signIn('ada', 'no').catch(() => {})
  assert.equal(refused.length, 1)
  Client.onRefused = () => {}
})
