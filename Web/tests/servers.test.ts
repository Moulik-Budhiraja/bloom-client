import { kept, own, serve, until, wait } from './setup'
import assert from 'node:assert/strict'
import { beforeEach, test } from 'node:test'
import { Client } from '../src/api/client'
import { Socket } from '../src/api/socket'
import * as accounts from '../src/state/accounts'
import { keyFor } from '../src/state/pages'
import { address, candidates, findServer, guestAt, quickest, reach } from '../src/state/servers'
import { downloadSummary } from '../src/pages/settings-account'
import { lookUpMissing } from '../src/ui/art'
import { clearArtwork } from '../src/ui/picture'
import { change, refreshSettings, settings } from '../src/state/preferences'

const ada = { User: { Id: 'ada', Name: 'Ada' }, AccessToken: 'local' }
const guest = { ...ada, AccessToken: 'other', ServerId: 'guest' }
const here = { Id: 'local', ServerName: 'Home' }
const site = { base: 'https://media.example/jellyfin', info: { Id: 'guest', ServerName: 'Media' } }
const alternate = 'https://fast.example'
const owner = () => accounts.client.value!
function answer() {
  return serve(({ path }) => {
    if (path === '/System/Info/Public') return here
    if (path.endsWith('/System/Info/Public')) return site.info
    if (path.endsWith('/Users/Me')) return ada.User
    return {}
  })
}
beforeEach(async () => {
  accounts.showSignIn()
  kept.clear()
  own.clear()
  answer()
  await accounts.start()
  accounts.add(ada)
})

test('server links retain the reverse proxy path and omit the Jellyfin UI and query', () => {
  assert.equal(address(' media.example:8443/jellyfin/web/index.html?x=1#/home '), 'https://media.example:8443/jellyfin')
  assert.equal(address('https://films.example/web/'), '')
  assert.equal(address('https://media.example/path///'), 'https://media.example/path')
  for (const invalid of ['', 'javascript://test', 'https://a:b@evil.example', 'http://media.example', '//evil.example', 'https://bad address']) assert.throws(() => address(invalid))
})

test('credentials, session pages, overrides and passcodes stay with each server even for identical user IDs', async () => {
  const local = accounts.current.value!
  await refreshSettings()
  change({ skipForward: 15 })
  accounts.add(guest, site)
  const remote = accounts.current.value!, key = accounts.accountKey(remote)
  assert.equal(accounts.accounts.value.length, 2)
  assert.notEqual(key, accounts.accountKey(local))
  assert.equal(keyFor('views'), key + '/views')
  assert.equal(accounts.server.value.ServerName, 'Media')
  assert.ok(!kept.get('jellyfin_credentials')?.includes('other'))
  await refreshSettings()
  assert.equal(settings.value.skipForward, 30)
  change({ skipForward: 60 })
  await accounts.setPasscode('1234')
  assert.equal(own.get('bloom.open/ada'), undefined)
  assert.equal(own.get('bloom.open/' + key), 'other')
  await accounts.open(local)
  await refreshSettings()
  assert.equal(settings.value.skipForward, 15)
  assert.equal(owner().token, 'local')
  assert.equal(keyFor('views'), 'ada/views')
  assert.equal(own.get('bloom.open/' + key), undefined)
  await accounts.open(accounts.accounts.value.find((a) => a.home)!)
  assert.equal(accounts.locked.value?.home, site.base)
  assert.equal(await accounts.unlock('1234'), true)
  assert.equal(owner().base, site.base)
  assert.equal(owner().token, 'other')
  await refreshSettings()
  assert.equal(settings.value.skipForward, 60)
  accounts.signOut(accounts.current.value!)
  assert.equal(owner().token, 'local')
  assert.equal(accounts.accounts.value.length, 1)
})

test('the remote address applies to both sign-in methods, API calls, streams, images and the live connection', async () => {
  const asked = answer()
  const found = await findServer(site.base)
  assert.deepEqual(found, site)
  const guestClient = guestAt(site.base)
  await guestClient.signIn('Ada', 'test')
  await guestClient.startQuickConnect()
  const from = new Client('token', 'ada', 'browser', site.base)
  await from.item('film')
  assert.deepEqual(asked.map((one) => one.path), ['/System/Info/Public', '/Users/AuthenticateByName', '/QuickConnect/Initiate', '/Items/film'].map((path) => site.base + path))
  assert.equal(asked.at(-1)?.query.get('userId'), 'ada')
  assert.equal(asked.at(-1)?.headers.Authorization, 'MediaBrowser Token="token"')
  assert.equal(from.downloadUrl('film'), site.base + '/Items/film/Download?ApiKey=token')
  for (const url of [from.imageUrl('film', 'Primary', 'tag', 400), from.chapterUrl('film', 2, 'tag', 80), from.userImageUrl({ ...ada.User, PrimaryImageTag: 'tag' }), from.streamUrl({ Id: 'film' }, false)]) assert.ok(url?.startsWith(site.base + '/'))
  const path = '/Videos/movie/master.m3u8?Codec=h264'
  for (const url of [path, '/jellyfin' + path, site.base + path]) assert.equal(from.playbackUrl(url), site.base + path)
  assert.throws(() => from.playbackUrl('//different.example/video'))
  let ws = ''
  globalThis.WebSocket = class { constructor(url: URL) { ws = url.href } close() {} } as never
  const socket = new Socket(from)
  socket.start()
  assert.equal(ws, 'wss://media.example/jellyfin/socket?ApiKey=token')
  socket.stop()
})

test('the first verified address wins, and an address serving a different library never receives the sign-in', async () => {
  const asked = serve(async ({ path }) => {
    if (path.endsWith('/System/Info/Public')) return path.startsWith('https://foreign') ? here : site.info
    if (path.startsWith(site.base)) await wait(50)
    return path.startsWith('https://wrong-user') ? { Id: 'someone' } : ada.User
  })
  accounts.add(guest, site)
  const key = owner().accountKey
  await assert.rejects(accounts.addAddress(owner(), 'https://foreign.example'), /different server/)
  assert.ok(!asked.some((one) => one.path.startsWith('https://foreign') && one.headers.Authorization.includes('other')))
  await assert.rejects(accounts.addAddress(owner(), 'https://wrong-user.example'), /not signed in/)
  await accounts.addAddress(owner(), alternate)
  assert.equal(owner().base, alternate)
  assert.deepEqual(accounts.alternatives(owner()), [site.base])
  assert.equal(owner().accountKey, key)
  await accounts.start()
  assert.equal(owner().base, alternate)
  assert.equal(owner().accountKey, key)
  accounts.removeAddress(owner(), site.base)
  assert.deepEqual(accounts.alternatives(owner()), [])
  assert.equal(owner().accountKey, key)
})

test('the hosted server keeps its old account key on a new network and goes back to its first address', async () => {
  let away = false
  serve(async ({ path }) => {
    if (path.endsWith('/System/Info/Public')) return here
    if (path.startsWith(alternate) !== away) await wait(45)
    return ada.User
  })
  await accounts.addAddress(owner(), alternate)
  assert.equal(owner().base, '')
  away = true
  await accounts.refreshAddress()
  assert.equal(owner().base, alternate)
  assert.equal(owner().accountKey, 'ada')
  away = false
  await accounts.refreshAddress()
  assert.equal(owner().base, '')
  assert.equal(owner().accountKey, 'ada')
  accounts.removeAddress(owner(), alternate)
  assert.equal(accounts.current.value?.addresses, undefined)
})

test('an offline account can use saved pages but cannot send a token to a reassigned address', async () => {
  accounts.add(guest, site)
  const key = owner().accountKey
  const asked = serve(() => here)
  await accounts.start()
  assert.equal(owner().accountKey, key)
  assert.equal(owner().token, null)
  await assert.rejects(owner().item('movie'), /reach/)
  assert.ok(!asked.some((one) => one.headers.Authorization.includes('other')))
  answer()
  await accounts.refreshAddress()
  assert.equal(owner().token, 'other')
})

test('an account switch while a new server is answering cancels the authenticated request', async () => {
  const local = accounts.current.value!
  accounts.add(guest, site)
  const other = accounts.current.value!
  await accounts.open(local)
  const asked = serve(async () => { await wait(); return site.info })
  const pending = accounts.open(other)
  await accounts.open(local)
  await pending
  assert.equal(owner().token, 'local')
  assert.ok(!asked.some((one) => one.path.endsWith('/Users/Me')))
})

test('an expired sign-in prompts only the affected account and only after trying the other addresses', async () => {
  accounts.add(guest, site)
  const from = owner()
  serve(({ path }) => {
    if (path.endsWith('/System/Info/Public')) return site.info
    if (path.startsWith(alternate)) return ada.User
    return new Response(null, { status: 401 })
  })
  assert.equal((await quickest(from, [site.base, alternate], 'guest', () => true))?.base, alternate)
  await accounts.start()
  assert.equal(accounts.expired.value?.home, site.base)
  assert.equal(accounts.accounts.value.find((one) => !one.home)?.token, 'local')
})

test('a network change suspends a sign-in if the saved host no longer serves this library', async () => {
  accounts.add(guest, site)
  const key = owner().accountKey
  const asked = serve(() => here)
  await accounts.refreshAddress()
  assert.equal(owner().token, null)
  assert.equal(accounts.current.value?.token, 'other')
  await assert.rejects(owner().items({}), /reach/)
  assert.ok(!asked.some((one) => one.headers.Authorization.includes('other')))
  answer()
  await accounts.refreshAddress()
  assert.equal(owner().accountKey, key)
  assert.equal(owner().token, 'other')
})

test('a second address answering a moment earlier does not interrupt playback', async () => {
  accounts.add(guest, site)
  serve(async ({ path }) => {
    if (path.endsWith('/System/Info/Public')) return site.info
    if (path.startsWith(site.base)) await Promise.resolve()
    return ada.User
  })
  const before = owner()
  await accounts.addAddress(before, alternate)
  assert.equal(owner(), before)
})

test('an address being removed while a probe is in flight cannot become active', async () => {
  accounts.add(guest, site)
  await accounts.addAddress(owner(), alternate)
  const asked = serve(async ({ path }) => {
    if (path.endsWith('/System/Info/Public')) { await wait(); return site.info }
    return ada.User
  })
  const pending = accounts.refreshAddress()
  accounts.removeAddress(owner(), alternate)
  await pending
  assert.equal(owner().base, site.base)
  assert.deepEqual(accounts.alternatives(owner()), [])
  assert.ok(!asked.some((one) => one.path === alternate + '/Users/Me'))
})

test('bare hosts try Jellyfin’s TLS port while explicit addresses and subdirectories stay intact', async () => {
  assert.deepEqual(candidates('media.example/movies/web/details.html?id=2'), ['https://media.example/movies', 'https://media.example:8920/movies'])
  assert.deepEqual(candidates('media.example:443/movies'), ['https://media.example/movies'])
  assert.deepEqual(candidates('https://media.example/movies'), ['https://media.example/movies'])
  assert.deepEqual(candidates('films.example'), [''])
  serve(({ path }) => path.includes(':8920') ? site.info : new Response(null, { status: 503 }))
  assert.equal((await reach(candidates('media.example'))).base, 'https://media.example:8920')
})

test('an expired account finds its own server through an alternate before asking for the password', async () => {
  const asked = serve(({ path }) => path.startsWith(site.base) ? here : site.info)
  assert.equal((await reach([site.base, alternate], site.info.Id)).base, alternate)
  await assert.rejects(reach([site.base], site.info.Id), /different server/)
  assert.ok(asked.every((one) => one.path.endsWith('/System/Info/Public') && !one.headers.Authorization.includes('Token=')))
})

test('clearing artwork drops lookups in flight, leaves other accounts alone and fetches a fresh image', async () => {
  const picture = { missing: [{ id: 'abc', kind: 'Primary' as const }], width: 180 }
  const a = owner(), b = new Client('t', 'other')
  let count = 0
  const asked = serve(async ({ headers }) => {
    const first = headers.Authorization.includes('local') && ++count === 1
    if (first) await wait(20)
    return { Images: [{ Type: 'Primary', Url: first ? 'https://img/old' : 'https://img/new' }] }
  })
  const first = lookUpMissing(picture, a)
  await lookUpMissing(picture, b)
  clearArtwork(a.accountKey)
  await first
  assert.equal(await lookUpMissing(picture, a), 'https://img/new')
  assert.equal(await lookUpMissing(picture, b), 'https://img/new')
  assert.equal(asked.length, 3)
})

test('Account links to the download count and completed bytes for the selected account alone', () => {
  const entries = [
    { account: 'ada', bytes: 1500000, complete: true },
    { account: 'ada', bytes: 400000, complete: false },
    { account: 'leo', bytes: 5000000, complete: true },
  ]
  assert.equal(downloadSummary(entries, 'ada'), '2 items, 1.5 MB')
  assert.equal(downloadSummary(entries, 'leo'), '1 item, 5 MB')
  assert.equal(downloadSummary(entries, 'nobody'), 'None')
})

test('signing out of an inactive account revokes its session through a verified alternate address', async () => {
  const local = accounts.current.value!
  accounts.add(guest, site)
  await accounts.addAddress(owner(), alternate)
  const remote = accounts.current.value!
  await accounts.open(local)
  const asked = serve(({ path }) => {
    if (path.startsWith(site.base)) return here
    if (path.endsWith('/System/Info/Public')) return site.info
    return ada.User
  })
  accounts.signOut(remote)
  await until(() => asked.some((one) => one.path === alternate + '/Sessions/Logout'))
  assert.ok(!asked.some((one) => one.path.startsWith(site.base) && one.headers.Authorization.includes('Token=')))
  assert.equal(owner().token, 'local')
})
