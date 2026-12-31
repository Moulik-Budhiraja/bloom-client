import test from 'node:test'
import assert from 'node:assert/strict'
import { wait } from './setup.mjs'
import { app, close, load, saveAccount, signOut, start, top, useAccount } from '../src/app.js'
import { accounts, checkAddress, fastest, remember, selectedAccount } from '../src/accounts.js'
import { chooseAccount, refreshAddress, resumeAccount } from '../src/accountPages.js'
import { accountKey, read, remove, write } from '../src/store.js'
import { memory, refresh, searched } from '../src/remembered.js'
import { SettingsPage } from '../src/settings.js'
import { SignInPage } from '../src/signin.js'
import { HomePage } from '../src/pages.js'
import { Page } from '../src/ui.js'

const a = { base: 'https://one.example', token: 'private-one', user: 'ada', userName: 'Ada', server: 'one', name: 'One', version: '10.11.0' }
const b = { ...a, base: 'https://two.example', token: 'private-two', server: 'two', name: 'Two' }
const words = (el) => (el.words || '') + el.children.map(words).join('')
const until = async (ready) => { for (let i = 0; i < 500 && !ready(); i++) await wait(5); assert.ok(ready()) }
const response = (data) => Response.json(data)
const answer = (server = a) => (url) => {
  if (url.endsWith('/System/Info/Public')) return response({ Id: server.server, ServerName: server.name, Version: server.version })
  if (url.endsWith('/Users/Me')) return response({ Id: server.user, Configuration: {} })
  if (/QuickConnect/.test(url)) return response(false)
  return response({ Items: [] })
}

function begin(t, request = answer()) {
  for (const key of ['accounts', 'account', 'server', 'remembered one/ada', 'remembered two/ada', 'page views one/ada', 'page views two/ada']) remove(key)
  t.mock.method(globalThis, 'fetch', async (...params) => request(...params))
  t.after(async () => { start(new Page()); useAccount(null); await new Promise(setImmediate) })
}

test('the existing sign-in migrates once, including its track choices and recent searches', (t) => {
  begin(t)
  write('account', a)
  write('page views ada', [{ Name: 'Shows' }])
  write('picks ada', [{ item: 'movie' }])
  write('remembered ada', { recent: [{ words: 'search' }] })
  assert.deepEqual(selectedAccount(), a)
  assert.equal(read('account'), null)
  assert.equal(read('page views one/ada')[0].Name, 'Shows')
  assert.equal(read('page views ada'), null)
  assert.deepEqual(read('picks one/ada'), [{ item: 'movie' }])
  assert.equal(read('remembered one/ada').recent[0].words, 'search')
  remember(b)
  assert.deepEqual(accounts().list, [a, b])
  assert.deepEqual(selectedAccount(), b)
})

test('the same user id on two servers keeps independent libraries and searches, even across a late reply and sign-out', async (t) => {
  begin(t)
  write('page views one/ada', [{ Id: 'one' }])
  write('page views two/ada', [{ Id: 'two' }])
  saveAccount(a)
  assert.equal(app.libraries[0].Id, 'one')
  await refresh()
  searched('first')
  let respond
  const updates = []
  const old = load('test', () => new Promise((resolve) => { respond = resolve }), (value) => updates.push(value), { keeps: true })
  saveAccount(b)
  assert.equal(app.libraries[0].Id, 'two')
  await refresh()
  assert.deepEqual(memory().recent, [])
  respond('first')
  await old
  assert.deepEqual(updates, [])
  assert.equal(read('page test two/ada'), null)
  await signOut()
  assert.equal(app.client, null)
  assert.deepEqual(accounts().list, [a])
  assert.equal(read('page views two/ada'), null)
  assert.equal(read('page views one/ada')[0].Id, 'one')
  assert.equal(read('remembered one/ada').recent[0].words, 'first')
  saveAccount(a)
  await refresh()
  assert.equal(memory().recent[0].words, 'first')
})

test('the account menu switches without signing out and accepts new sign-ins with their own device ids', async (t) => {
  const deviceIds = []
  begin(t, (url, { headers }) => {
    if (!url.endsWith('/Users/AuthenticateByName')) return answer()(url)
    deviceIds.push(/DeviceId="([^"]+)"/.exec(headers.Authorization)[1])
    return response({ User: { Id: 'ben', Name: 'Ben' }, AccessToken: 'private-ben' })
  })
  saveAccount(a)
  write('server', { base: a.base, server: a.server, name: a.name, version: a.version })
  const previous = app.client.deviceId
  chooseAccount()
  assert.equal(app.client, null)
  top().key('down')
  top().key('ok')
  assert.ok(top() instanceof SignInPage)
  top().key('ok')
  top().name.el.value = 'Ben'
  top().password.el.value = 'example'
  await top().go()
  assert.notEqual(previous, app.client.deviceId)
  assert.equal(app.client.deviceId, deviceIds[0])
  assert.equal(accounts().list.length, 2)
  chooseAccount()
  top().key('up')
  top().key('ok')
  await until(() => top() instanceof HomePage)
  assert.equal(app.client.token, a.token)
  assert.equal(app.client.deviceId, previous)
  assert.equal(close(), false)
})

function go(label) {
  const page = top()
  page.show('Account')
  const line = page.lines.find((line) => words(line.el.children[0]) === label)
  assert.ok(line, label)
  page.focus(line)
  page.key('ok')
}
const type = (value) => { top().input.el.value = value; top().input.done() }

test('the passcode protects the saved token and blocks any Jellyfin calls until the correct passcode', async (t) => {
  const calls = []
  begin(t, (url) => { calls.push(url); return answer()(url) })
  saveAccount(a)
  start(new SettingsPage())
  go('Passcode')
  type('first'); type('second')
  assert.equal(selectedAccount().lock, undefined)
  go('Passcode')
  type('correct'); type('correct')
  await until(() => selectedAccount().lock)
  assert.equal(selectedAccount().token, undefined)
  assert.ok(!localStorage.getItem('accounts').includes(a.token))
  const credential = localStorage.getItem('credential one/ada')
  assert.ok(!credential.includes('correct') && !credential.includes(a.token))
  useAccount(null)
  calls.length = 0
  resumeAccount()
  assert.equal(top().input.el.type, 'password')
  type('wrong')
  await until(() => words(top().status).includes('isn’t the passcode'))
  assert.equal(app.client, null)
  assert.deepEqual(calls, [])
  type('correct')
  await until(() => app.client)
  assert.equal(app.client.token, a.token)
  assert.equal(selectedAccount().token, undefined)
  start(new SettingsPage())
  go('Passcode')
  assert.equal(selectedAccount().token, a.token)
  assert.ok(!selectedAccount().lock)
})

test('foreign addresses never receive a token, a different user is rejected, and a verified alternate works', async (t) => {
  const checks = [], fast = 'https://fast.example', wrong = 'https://wrong.example'
  begin(t, async (url, { headers }) => {
    if (headers.Authorization.includes(a.token)) checks.push(new URL(url).origin)
    if (url.startsWith(b.base)) return answer(b)(url)
    if (url.startsWith(wrong)) return answer({ ...a, user: 'someone-else' })(url)
    if (url.startsWith(a.base)) await wait(50)
    return answer()(url)
  })
  await assert.rejects(checkAddress(a, b.base), /different server/)
  assert.deepEqual(checks, [])
  await assert.rejects(checkAddress(a, wrong), /not signed in/)
  assert.deepEqual(checks, [wrong])
  saveAccount(a)
  start(new SettingsPage())
  go('Other addresses')
  type(fast)
  await until(() => app.account.base === fast)
  assert.deepEqual(app.account.others, [a.base])
  assert.equal(app.client.base, fast)
  assert.equal(selectedAccount().base, fast)
  // The add button keeps focus while the new choice appears beside it.
  top().key('left')
  top().key('ok')
  assert.deepEqual(app.account.others, [])
})

test('an address race cannot reopen an old account or replace a sign-in on another server', async (t) => {
  begin(t, async (url) => { if (url.startsWith(a.base)) await wait(30); return answer()(url) })
  saveAccount({ ...a, others: ['https://fast.example'] })
  const race = refreshAddress()
  saveAccount(b)
  await race
  assert.equal(accountKey(app.account), 'two/ada')
  assert.deepEqual(selectedAccount(), b)
})

test('when all addresses are unreachable the cached account can still open', async (t) => {
  begin(t, () => { throw Error('offline') })
  const offline = { ...a, others: ['https://away.example'] }
  assert.deepEqual(await fastest(offline), { account: offline, offline: true })
})

test('clearing saved artwork forgets this server’s addresses and leaves the other server alone', (t) => {
  begin(t)
  const other = 'https://alternate.example'
  saveAccount({ ...a, others: [other] })
  for (const base of [a.base, b.base, other]) write('art ' + base, { old: 'image' })
  start(new SettingsPage())
  go('Saved artwork')
  assert.equal(read('art ' + a.base), null)
  assert.equal(read('art ' + other), null)
  assert.deepEqual(read('art ' + b.base), { old: 'image' })
})

test('a full TV can sign out even when it can’t rewrite the roster, without losing the other sign-in', async (t) => {
  begin(t)
  saveAccount(a)
  saveAccount(b)
  assert.equal(JSON.parse(localStorage.getItem('credential two/ada')).token, b.token)
  const failed = t.mock.method(localStorage, 'setItem', () => { throw Error('Full') })
  assert.equal(await signOut(), false)
  assert.equal(app.client, null)
  assert.equal(selectedAccount(), undefined)
  assert.deepEqual(accounts().list, [a])
  assert.equal(localStorage.getItem('credential two/ada'), null)
  assert.ok(!localStorage.getItem('accounts').includes(b.token))
  failed.mock.restore()
  resumeAccount()
  assert.equal(app.client, null)
  assert.ok(!words(top().el).includes(b.name))
  top().key('ok')
  await until(() => app.client)
  assert.equal(app.client.token, a.token)
})

test('a network change blocks preferences, streaming credentials and page refresh while every address is rejected', async (t) => {
  const calls = []
  let swapped = false
  begin(t, async (url, { headers }) => {
    if (swapped) {
      calls.push({ url, auth: headers.Authorization })
      await wait(10)
      return answer(b)(url)
    }
    return answer()(url)
  })
  saveAccount({ ...a, others: ['https://alternate.example'] })
  await refresh()
  await new Promise(setImmediate)
  const { client } = app
  start(new Page())
  let refreshed = false
  top().shown = () => { refreshed = true }
  swapped = true
  const work = refreshAddress(true)
  assert.equal(client.token, '')
  await assert.rejects(client.settings(), { isAway: true })
  await work
  assert.equal(refreshed, false)
  assert.equal(app.client, null)
  assert.equal(client.token, '')
  await assert.rejects(client.me(), { isAway: true })
  assert.equal(calls.length, 2)
  assert.ok(calls.every(({ url, auth }) => url.endsWith('/System/Info/Public') && !auth.includes(a.token)))
})

test('a single saved address is checked again at launch, and a removed alternate can’t finish verification', async (t) => {
  const calls = []
  begin(t, (url, { headers }) => { calls.push(headers.Authorization); return answer(b)(url) })
  remember(a)
  resumeAccount()
  await until(() => words(top().status).includes('Try again'))
  assert.equal(app.client, null)
  await assert.rejects(checkAddress(b, b.base, () => false), /address changed/)
  assert.equal(calls.length, 2)
  assert.ok(calls.every((auth) => !auth.includes(a.token) && !auth.includes(b.token)))
})

test('an offline launch can use the cached library but resumes authenticated work only after a matching public reply', async (t) => {
  let offline = true
  const calls = []
  begin(t, (url, { headers }) => {
    calls.push({ url, auth: headers.Authorization })
    if (offline) throw Error('offline')
    return answer()(url)
  })
  remember(a)
  write('page views one/ada', [{ Id: 'library', Name: 'Shows', CollectionType: 'tvshows' }])
  resumeAccount()
  await until(() => app.client)
  assert.equal(app.libraries[0].Id, 'library')
  assert.equal(app.client.offline, true)
  await assert.rejects(app.client.settings(), { isAway: true })
  assert.ok(calls.every(({ auth }) => !auth.includes(a.token)))
  calls.length = 0
  offline = false
  await refreshAddress()
  assert.equal(app.client.offline, false)
  assert.equal(app.client.token, a.token)
  assert.ok(calls[0].url.endsWith('/System/Info/Public'))
  assert.ok(!calls[0].auth.includes(a.token))
  assert.ok(calls[1].url.endsWith('/Users/Me'))
  assert.ok(calls[1].auth.includes(a.token))
})

test('legacy sign-ins without a server id can still wake using the original server', async (t) => {
  begin(t)
  saveAccount({ ...a, server: undefined })
  const page = new Page()
  start(page)
  let shown = false
  page.shown = () => { shown = true }
  await refreshAddress(true)
  assert.equal(shown, true)
  assert.equal(app.client.base, a.base)
  assert.equal(app.client.token, a.token)
})

test('offline playback wakes immediately even when the server stays unavailable', async (t) => {
  begin(t, () => { throw Error('offline') })
  saveAccount(a)
  let count = 0
  app.player = { offline: true, wake: () => { count++ }, leave() { app.player = null } }
  const waking = refreshAddress(true)
  assert.equal(count, 1)
  await waking
  assert.equal(count, 1)
  assert.equal(app.client.offline, true)
})

test('a live player waits for its own address to pass the identity check before waking', async (t) => {
  let swapped = false
  begin(t, (url) => answer(swapped && url.startsWith(a.base) ? b : a)(url))
  saveAccount({ ...a, others: ['https://alternate.example'] })
  let count = 0
  app.player = { wake: () => { count++ }, leave() { app.player = null } }
  await refreshAddress(true)
  assert.equal(count, 1)
  swapped = true
  await refreshAddress(true)
  assert.equal(count, 1)
  assert.equal(app.client, null)
})
