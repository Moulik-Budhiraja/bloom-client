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

test('Jellyfin 10.8 uses the user routes for Quick Connect, browsing, resume, pictures and edits', async () => {
  const owner = new Client('token', 'u')
  owner.serverVersion = '10.8.13'
  const asked = serve(({ path }) => path.endsWith('/Latest') ? [] : { Items: [] })
  await owner.startQuickConnect()
  await owner.views()
  await owner.resume()
  await owner.latest({ Id: 'music' })
  await owner.item('film')
  await owner.extras('film')
  await owner.genres('albums', 'MusicAlbum')
  await owner.genres('shows', 'Series')
  await owner.saveConfiguration({})
  await owner.setPlayed(true, 'film')
  await owner.setFavorite(false, 'film')
  await owner.setPosition(345, 'film')
  assert.deepEqual(await owner.collectionsWith('film'), [])
  assert.deepEqual(asked.map((one) => one.method + ' ' + one.path), [
    'GET /QuickConnect/Initiate', 'GET /Users/u/Views', 'GET /Users/u/Items/Resume',
    'GET /Users/u/Items/Latest', 'GET /Users/u/Items/Latest', 'GET /Users/u/Items/film', 'GET /Users/u/Items/film/SpecialFeatures',
    'GET /MusicGenres', 'GET /Genres', 'POST /Users/u/Configuration', 'POST /Users/u/PlayedItems/film',
    'DELETE /Users/u/FavoriteItems/film', 'DELETE /Users/u/PlayingItems/film',
  ])
  assert.equal(asked.at(-1)?.query.get('positionTicks'), '345')
  assert.match(owner.userImageUrl({ Id: 'u', PrimaryImageTag: 'tag' })!, /^\/Users\/u\/Images\/Primary\?/)
})

test('10.9 uses modern library routes and the plugin for intro and credits, including the first intro-only plugin', async () => {
  const owner = new Client('token', 'u')
  owner.serverVersion = '10.9.0'
  const intro = { Valid: true, IntroStart: 10.5, IntroEnd: 40 }
  const asked = serve(({ path }) => {
    if (path === '/QuickConnect/Initiate' || path === '/UserViews') return { Items: [] }
    if (path === '/Episode/both/IntroSkipperSegments') return { Introduction: intro, Credits: { ...intro, IntroStart: 70, IntroEnd: 90 } }
    if (path === '/Episode/old/IntroTimestamps/v1') return intro
    if (path === '/Episode/bad/IntroSkipperSegments') return { Introduction: { ...intro, Valid: false }, Credits: { ...intro, IntroEnd: 3 } }
    if (path === '/Episode/error/IntroSkipperSegments') return new Response(null, { status: 500 })
  })
  await owner.startQuickConnect()
  await owner.views()
  assert.equal(asked[0].method, 'POST')
  assert.equal(asked[1].path, '/UserViews')
  assert.deepEqual((await owner.segments('both')).map((one) => [one.Type, one.StartTicks, one.EndTicks]), [['Intro', 105000000, 400000000], ['Outro', 700000000, 900000000]])
  assert.equal((await owner.segments('old'))[0].Type, 'Intro')
  for (const id of ['none', 'bad', 'error']) assert.deepEqual(await owner.segments(id), [])
  assert.equal(asked.filter((one) => one.path.startsWith('/Episode/error/')).length, 1)
})

test('10.10 and later use server segments even on a development build', async () => {
  const owner = new Client('token', 'u')
  const asked = serve(() => ({ Items: [{ Type: 'Recap' }] }))
  for (const version of ['10.10-unstable', '10.11.1', '11.0', undefined]) {
    owner.serverVersion = version
    assert.deepEqual(await owner.segments('show'), [{ Type: 'Recap' }])
    assert.equal(asked.at(-1)?.path, '/MediaSegments/show')
  }
})
