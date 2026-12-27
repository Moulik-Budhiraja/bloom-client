import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { test } from 'node:test'
import { runInNewContext } from 'node:vm'

const script = readFileSync('server/native.js', 'utf8')
const CHROME = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36'
const ID = '0123456789abcdef0123456789abcdef'

/** Opens Jellyfin's own page at an address, and gives what can be done with it. */
function open(address: string, { agent = CHROME, more = {}, kept = {} as Record<string, string>, all = {} as Record<string, string>, framed = false } = {}) {
  const url = new URL(address, 'https://films.example'), left: string[] = [], listeners: Record<string, (event?: unknown) => void> = {}
  const storageOf = (kept: Record<string, string>) => ({ getItem: (name: string) => kept[name] ?? null, setItem: (name: string, value: string) => { kept[name] = value } })
  const page: any = {
    navigator: { userAgent: agent }, location: { search: url.search, hash: url.hash, replace: (to: string) => left.push(to) },
    sessionStorage: storageOf(kept), localStorage: storageOf(all),
    history: { pushState(_: unknown, __: string, to: string) { page.location.hash = new URL(to, url).hash }, replaceState(_: unknown, __: string, to: string) { page.location.hash = new URL(to, url).hash } },
    addEventListener: (name: string, run: (event?: unknown) => void) => { listeners[name] = run }, ...more,
  }
  page.window = page.self = page
  page.top = framed ? {} : page
  runInNewContext(script, page)
  return { left, kept, page, tell: (name: string, event?: unknown) => listeners[name]?.(event) }
}
const goesTo = (address: string, about = {}) => open(address, about).left[0] ?? null

test('people who come for films get Bloom, also with an old address', () => {
  assert.equal(goesTo('/web/'), '/#/')
  assert.equal(goesTo('/web/index.html#/home.html'), '/#/')
  assert.equal(goesTo('/web/#/login.html?serverid=x&url=%2Fhome'), '/#/')
  assert.equal(goesTo(`/web/#/details?id=${ID}&serverId=x`), `/#/title/${ID}`)
  assert.equal(goesTo(`/web/index.html#!/details?id=${ID}`), `/#/title/${ID}`)
  assert.equal(goesTo(`/web/#/movies.html?topParentId=${ID}&collectionType=movies`), `/#/library/${ID}`)
  assert.equal(goesTo(`/web/#/list.html?parentId=${ID}`), `/#/library/${ID}`)
  assert.equal(goesTo('/web/#/search.html?query=x'), '/#/search')
  assert.equal(goesTo('/web/#/quickconnect'), '/#/settings')
  assert.equal(goesTo('/web/#/mypreferencesmenu'), '/#/settings')
})
test("an address can't lead anywhere else", () => {
  assert.equal(goesTo('/web/#/details?id=javascript:alert(1)'), '/#/')
  assert.equal(goesTo('/web/#//example.com/details?id=../../x'), '/#/')
})
test('what only Jellyfin has stays with Jellyfin', () => {
  for (const place of ['dashboard', 'dashboard/users/profile?userId=x', 'dashboard.html', 'metadata?id=x', 'configurationpage?name=x', 'wizard/start', 'userprofile?userId=x', 'forgotpassword', 'forgotpasswordpin']) assert.equal(goesTo('/web/#/' + place), null, place)
})
test('leaving the dashboard for a page that Bloom has leads there', () => {
  const { left, page } = open('/web/#/dashboard')
  page.history.pushState(null, '', '#/dashboard/plugins')
  assert.deepEqual(left, [])
  page.history.pushState(null, '', '#/home')
  assert.deepEqual(left, ['/#/'])
  // It only leaves once, although the page keeps going until the next one is there.
  page.history.replaceState(null, '', '#/home?tab=1')
  assert.deepEqual(left, ['/#/'])
  const typed = open('/web/#/dashboard')
  typed.page.location.hash = `#/details?id=${ID}`
  typed.tell('hashchange')
  assert.deepEqual(typed.left, [`/#/title/${ID}`])
})
test("Jellyfin's old pages can still be asked for", () => {
  const first = open('/web/?native')
  assert.deepEqual(first.left, [])
  assert.equal(goesTo('/web/#/home', { kept: first.kept }), null)
  assert.equal(goesTo('/web/?alternative#/home'), '/#/')
})
test("Jellyfin's apps keep the pages they show", () => {
  const phone = 'Mozilla/5.0 (iPhone; CPU iPhone OS 26_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko)'
  assert.equal(goesTo('/web/', { agent: phone + ' Mobile/15E148' }), null)
  assert.equal(goesTo('/web/', { agent: phone + ' Version/26.1 Mobile/15E148 Safari/604.1' }), '/#/')
  assert.equal(goesTo('/web/', { agent: 'Mozilla/5.0 (Linux; Android 15; Pixel 9; wv) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/140.0 Mobile Safari/537.36' }), null)
  assert.equal(goesTo('/web/', { agent: 'Mozilla/5.0 (Web0S; Linux/SmartTV) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/94.0 Safari/537.36 WebAppManager' }), null)
  assert.equal(goesTo('/web/', { agent: 'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) QtWebEngine/6.5 Chrome/108 Safari/537.36' }), null)
  assert.equal(goesTo('/web/', { more: { NativeShell: {} } }), null)
  assert.equal(goesTo('/web/', { framed: true }), null)
  assert.equal(goesTo('/web/', { agent: 'Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:140.0) Gecko/20100101 Firefox/140.0' }), '/#/')
})
test("Jellyfin's old page on someone's home screen leads to Bloom like everywhere else", () => {
  const agent = 'Mozilla/5.0 (iPhone; CPU iPhone OS 26_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148'
  assert.equal(goesTo('/web/', { agent, more: { navigator: { userAgent: agent, standalone: true } } }), '/#/')
})
test('the dashboard of someone with a passcode is only open where they gave it', () => {
  const shared = (UserId: string | null, AccessToken: string | null) => JSON.stringify({ Servers: [{ Id: 'other', UserId: null, AccessToken: null }, { Id: 'server', UserId, AccessToken }] })
  const all: Record<string, string> = { 'bloom.server': '{"Id":"server"}', 'bloom.accounts': '[{"userId":"ada","sealed":"x"},{"userId":"leo","token":"l"}]', jellyfin_credentials: shared('ada', 'secret') }
  const one = () => JSON.parse(all.jellyfin_credentials).Servers[1]
  // Another tab, or the next day.
  assert.equal(goesTo('/web/#/dashboard', { all }), '/')
  assert.deepEqual([one().UserId, one().AccessToken], [null, null])
  // The tab where it was given, also after reloading it.
  const kept = { 'bloom.current': 'ada', 'bloom.open/ada': 'secret' }
  for (const round of [1, 2]) {
    const page = open('/web/#/dashboard', { all, kept })
    assert.deepEqual([page.left, one().UserId, one().AccessToken], [[], 'ada', 'secret'], `round ${round}`)
    assert.equal(JSON.parse(all.jellyfin_credentials).Servers[0].AccessToken, null)
    page.tell('pagehide')
    assert.ok(!all.jellyfin_credentials.includes('secret'), 'it was still there after leaving')
    page.tell('pageshow', { persisted: true })
    assert.equal(one().AccessToken, 'secret')
    page.tell('pagehide')
  }
  // Someone without a passcode stays signed in on both.
  all.jellyfin_credentials = shared('leo', 'l')
  open('/web/#/dashboard', { all }).tell('pagehide')
  assert.equal(one().AccessToken, 'l')
})

const front = readFileSync('server/front.js', 'utf8')
test("Jellyfin's apps and old browsers get Jellyfin's pages at the front as well", () => {
  const visit = (more: Record<string, unknown> = {}, isOld = false) => {
    const left: string[] = [], page: any = { location: { replace: (to: string) => left.push(to) }, structuredClone() {}, HTMLScriptElement: class { get noModule() { return false } }, HTMLElement: class { get inert() { return false } }, ...more }
    page.window = page
    runInNewContext((isOld ? 'delete Array.prototype.findLast;' : '') + front, page)
    return left[0] ?? null
  }
  assert.equal(visit(), null)
  assert.equal(visit({ ExpoAppInfo: {} }), '/web/')
  assert.equal(visit({ NativeInterface: {} }), '/web/')
  assert.equal(visit({}, true), '/web/?native')
  assert.equal(visit({ structuredClone: undefined }), '/web/?native')
})
test('apps that name themselves are the same at the front and in front of /web/', () => {
  const names = (text: string) => /jellyfin\|QtWebEngine[^"/]*/.exec(text)![0]
  assert.equal(names(readFileSync('server/bloom.conf.template', 'utf8')), names(script))
})
