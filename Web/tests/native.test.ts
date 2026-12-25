import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { test } from 'node:test'
import { runInNewContext } from 'node:vm'

const script = readFileSync('server/native.js', 'utf8')
const CHROME = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36'
const ID = '0123456789abcdef0123456789abcdef'

/** Opens Jellyfin's own page at an address, and gives what can be done with it. */
function open(address: string, { agent = CHROME, more = {}, kept = {} as Record<string, string>, framed = false } = {}) {
  const url = new URL(address, 'https://films.example'), left: string[] = [], listeners: Record<string, () => void> = {}
  const page: any = {
    navigator: { userAgent: agent }, location: { search: url.search, hash: url.hash, replace: (to: string) => left.push(to) },
    sessionStorage: { getItem: (name: string) => kept[name] ?? null, setItem: (name: string, value: string) => { kept[name] = value } },
    history: { pushState(_: unknown, __: string, to: string) { page.location.hash = new URL(to, url).hash }, replaceState(_: unknown, __: string, to: string) { page.location.hash = new URL(to, url).hash } },
    addEventListener: (name: string, run: () => void) => { listeners[name] = run }, ...more,
  }
  page.window = page.self = page
  page.top = framed ? {} : page
  runInNewContext(script, page)
  return { left, kept, page, tell: (name: string) => listeners[name]?.() }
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
