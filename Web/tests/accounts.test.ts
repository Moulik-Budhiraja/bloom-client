import { kept, own, serve, tell, wait } from './setup'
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
  own.clear()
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
  own.clear()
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
test('someone with a passcode is asked for it again after someone else was in front', async () => {
  accounts.add(leo)
  accounts.add(ada)
  await accounts.setPasscode('1234')
  await accounts.start()
  assert.equal(token(), 'token-a', 'reloading asked for it')
  accounts.open(accounts.accounts.value.find((one) => one.userId === 'leo')!)
  assert.equal(token(), 'token-l')
  accounts.open(accounts.accounts.value.find((one) => one.userId === 'ada')!)
  assert.equal(token(), undefined)
  assert.equal(accounts.locked.value?.userId, 'ada')
  assert.ok(![...kept.values(), ...own.values()].some((one) => one.includes('token-a')))
})
test("a sign-in that ended keeps nobody else out, and Back doesn't lead into their library", () => {
  accounts.add(ada)
  accounts.add(leo)
  accounts.expire()
  assert.equal(accounts.expired.value?.userId, 'leo')
  assert.equal(accounts.canReturn.value, false)
  accounts.returnToLast()
  assert.equal(token(), undefined)
  accounts.open(accounts.accounts.value.find((one) => one.userId === 'ada')!)
  assert.equal(token(), 'token-a')
  accounts.showSignIn()
  assert.equal(accounts.canReturn.value, true)
  accounts.returnToLast()
  assert.equal(token(), 'token-a')
})
test('Back from the sign-in page leads to the passcode it was opened from', async () => {
  accounts.add(ada)
  accounts.add(leo)
  await accounts.setPasscode('1234')
  own.clear()
  await accounts.start()
  assert.equal(accounts.locked.value?.userId, 'leo')
  accounts.showSignIn()
  assert.deepEqual([accounts.locked.value, accounts.canReturn.value], [null, true])
  accounts.returnToLast()
  assert.deepEqual([accounts.locked.value?.userId, token()], ['leo', undefined])
})
test('Back from a page that asks for someone else leads to whoever was here', async () => {
  const kid = { User: { Id: 'kid', Name: 'Kid' }, AccessToken: 'token-k' }, find = (id: string) => accounts.accounts.value.find((one) => one.userId === id)!
  const back = () => { accounts.returnToLast(); return token() ?? accounts.locked.value?.userId }
  accounts.add(kid)
  accounts.expire()
  accounts.add(ada)
  // The password, as the server has ended their sign-in.
  accounts.open(find('kid'))
  assert.deepEqual([accounts.expired.value?.userId, accounts.canReturn.value], ['kid', true])
  assert.equal(back(), 'token-a')
  // It's the last one who was here, and not someone from before.
  accounts.showSignIn()
  accounts.add(leo)
  accounts.open(find('kid'))
  assert.equal(back(), 'token-l')
  // The passcode, and then someone else after all.
  await accounts.setPasscode('1234')
  accounts.open(find('ada'))
  accounts.open(find('leo'))
  accounts.showSignIn()
  assert.equal(back(), 'token-a')
  accounts.showSignIn()
  accounts.open(find('leo'))
  accounts.showSignIn()
  assert.equal(back(), 'token-a')
})
test('a new tab belongs to whoever was in the tab it was opened from', async () => {
  accounts.followOtherTabs()
  accounts.add(ada)
  kept.set('bloom.accounts', JSON.stringify([...accounts.accounts.value, { userId: 'leo', userName: 'Leo', token: 'token-l' }]))
  kept.set('bloom.current', JSON.stringify('leo'))
  tell('focus')
  // It has nothing of its own yet.
  own.clear()
  await accounts.start()
  assert.equal(accounts.current.value?.userId, 'ada')
})
test("another tab's changes stay when this one makes its own", async () => {
  accounts.add(ada)
  // The other tab set a passcode, and this one hasn't heard of it yet.
  const sealed = await accounts.seal('token-a', '1234')
  kept.set('bloom.accounts', JSON.stringify([{ userId: 'ada', userName: 'Ada', sealed }]))
  accounts.add(leo)
  assert.deepEqual(accounts.accounts.value.map((one) => [one.userId, one.token, !!one.sealed]), [['ada', undefined, true], ['leo', 'token-l', false]])
  assert.ok(!kept.get('bloom.accounts')!.includes('token-a'))
})
test('what happens to an account in another tab happens here too', async () => {
  const other = (all: unknown[]) => { kept.set('bloom.accounts', JSON.stringify(all)); tell('storage', { key: 'bloom.accounts' }) }
  accounts.followOtherTabs()
  accounts.add(ada)
  // Signed in anew there, which ends the sign-in that this tab has.
  other([{ userId: 'ada', userName: 'Ada', token: 'token-b' }])
  assert.equal(token(), 'token-b')
  other([{ userId: 'ada', userName: 'Ada', sealed: await accounts.seal('token-b', '1234') }])
  assert.equal(token(), 'token-b')
  await accounts.start()
  assert.equal(token(), 'token-b', 'the tab that was open asked for the passcode')
  other([])
  assert.equal(token(), undefined)
  assert.equal(accounts.current.value, null)
})
test('a tab stays with its person after a reload', async () => {
  accounts.add(leo)
  accounts.add(ada)
  kept.set('bloom.current', JSON.stringify('leo'))
  await accounts.start()
  assert.equal(accounts.current.value?.userId, 'ada')
})
test('a browser that keeps nothing still lets people in', async () => {
  const [local, session] = [globalThis.localStorage, globalThis.sessionStorage], refuse = { get() { throw new Error('denied') }, configurable: true }
  Object.defineProperties(globalThis, { localStorage: refuse, sessionStorage: refuse })
  try {
    await accounts.start()
    accounts.add(ada)
    assert.equal(token(), 'token-a')
    accounts.signOut(accounts.current.value!)
    assert.equal(token(), undefined)
  } finally { Object.defineProperties(globalThis, { localStorage: { value: local, configurable: true, writable: true }, sessionStorage: { value: session, configurable: true, writable: true } }) }
})
