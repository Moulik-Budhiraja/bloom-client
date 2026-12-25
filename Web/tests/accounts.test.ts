import { kept, serve, wait } from './setup'
import assert from 'node:assert/strict'
import { beforeEach, test } from 'node:test'
import * as accounts from '../src/state/accounts'

const ada = { User: { Id: 'ada', Name: 'Ada', Policy: { IsAdministrator: true } }, AccessToken: 'token-a', SessionInfo: { DeviceId: 'here-bloom' } }
const leo = { User: { Id: 'leo', Name: 'Leo' }, AccessToken: 'token-l', SessionInfo: { DeviceId: 'here-bloom' } }
const token = () => accounts.client.value?.token
const shared = () => accounts.native.read().find((one) => one.Id === 'server')
/** A server that knows these sign-ins. */
const server = (known: Record<string, unknown>) => serve(({ path, headers }) => {
  if (path === '/System/Info/Public') return { Id: 'server', ServerName: 'Home' }
  const token = /Token="([^"]+)"/.exec(headers.Authorization)?.[1] ?? ''
  if (path === '/Users/Me') return known[token] ?? new Response(null, { status: 401 })
  return {}
})
beforeEach(async () => {
  for (const one of [...accounts.accounts.value]) accounts.signOut(one)
  await wait()
  kept.clear()
  server({})
  await accounts.start()
})

test('nobody gets in without a sign-in', async () => {
  assert.equal(accounts.client.value, null)
  assert.equal(accounts.current.value, null)
})
test("someone who's signed in on Jellyfin's own pages is signed in here too", async () => {
  kept.set('jellyfin_credentials', JSON.stringify({ Servers: [{ Id: 'server', UserId: 'ada', AccessToken: 'old' }] }))
  server({ old: ada.User })
  await accounts.start()
  assert.equal(accounts.current.value?.userName, 'Ada')
  assert.equal(accounts.current.value?.isAdmin, true)
  assert.equal(accounts.client.value?.token, 'old')
})
test('a sign-in from there that has ended, or is for another server, lets nobody in', async () => {
  kept.set('jellyfin_credentials', JSON.stringify({ Servers: [{ Id: 'server', UserId: 'ada', AccessToken: 'ended' }] }))
  await accounts.start()
  assert.equal(accounts.current.value, null)
  kept.set('jellyfin_credentials', JSON.stringify({ Servers: [{ Id: 'another', UserId: 'ada', AccessToken: 'old' }] }))
  server({ old: ada.User })
  await accounts.start()
  assert.equal(accounts.current.value, null)
})
test("Jellyfin's own pages open as the same person, and as nobody after signing out", () => {
  accounts.add(ada)
  assert.deepEqual([shared()?.UserId, shared()?.AccessToken], ['ada', 'token-a'])
  accounts.add(leo)
  assert.deepEqual([shared()?.UserId, shared()?.AccessToken], ['leo', 'token-l'])
  accounts.signOut(accounts.current.value!)
  assert.equal(accounts.current.value?.userId, 'ada')
  assert.equal(shared()?.AccessToken, 'token-a')
  accounts.signOut(accounts.current.value!)
  assert.equal(accounts.current.value, null)
  assert.equal(shared()?.AccessToken, null)
})
test('signing out ends the sign-in on the server', () => {
  accounts.add(ada)
  const asked = server({})
  accounts.signOut(accounts.current.value!)
  assert.deepEqual(asked.map((one) => [one.path, one.headers.Authorization]), [['/Sessions/Logout', 'MediaBrowser Token="token-a"']])
  assert.ok(![...kept.values()].some((one) => one.includes('token-a')))
})
test('a passcode hides the sign-in', async () => {
  accounts.add(ada)
  await accounts.setPasscode('1234')
  assert.ok(![...kept.values()].some((one) => one.includes('token-a')), 'the token can still be read')
  sessionStorage.removeItem('bloom.open/ada')
  await accounts.start()
  assert.equal(token(), undefined)
  assert.equal(accounts.locked.value?.userId, 'ada')
  assert.equal(await accounts.unlock('4321'), false)
  assert.equal(token(), undefined)
  assert.equal(await accounts.unlock('1234'), true)
  assert.equal(token(), 'token-a')
  await accounts.setPasscode(null)
  assert.equal(accounts.accounts.value[0].token, 'token-a')
})
test('a sign-in that the server ended asks for the password, and nothing of it is left', () => {
  accounts.add(ada)
  accounts.expire()
  assert.equal(accounts.expired.value?.userName, 'Ada')
  assert.equal(accounts.client.value, null)
  assert.ok(![...kept.values()].some((one) => one.includes('token-a')))
})
