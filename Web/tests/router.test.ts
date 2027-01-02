import { current, entries, follow, wait } from './setup'
import assert from 'node:assert/strict'
import { test } from 'node:test'
import * as router from '../src/state/router'

const ID = '0123456789abcdef0123456789abcdef', OTHER = 'fedcba9876543210fedcba9876543210'

test('every page has an address that leads back to it', (t) => {
  t.mock.timers.enable({ apis: ['Date'], now: new Date(2026, 11, 31) })
  const all: router.Route[] = [{ page: 'home' }, { page: 'search' }, { page: 'settings' }, { page: 'wrapped' }, { page: 'title', id: ID }, { page: 'library', id: ID }, { page: 'genre', id: ID, library: OTHER }]
  for (const one of all) assert.deepEqual(router.parse(router.hashOf(one)), one)
})
test("addresses from Jellyfin's own pages lead to the title, and broken ones home", () => {
  assert.deepEqual(router.parse(`#/details?id=${ID}&serverId=x`), { page: 'title', id: ID })
  assert.deepEqual(router.parse('#/title/01234567-89ab-cdef-0123-456789abcdef'), { page: 'title', id: ID })
  for (const hash of ['', '#', '#/title', '#/title/<script>', '#/nothing/else', '#/library/../x']) assert.deepEqual(router.parse(hash), { page: 'home' }, hash)
})
test('Back returns to the page as it was left', async () => {
  router.startRouter()
  router.open({ page: 'library', id: ID })
  await wait()
  const library = router.page.value
  router.remember(library.key, { top: 1200 })
  router.open({ page: 'title', id: OTHER })
  await wait()
  assert.equal(entries[current].hash, `#/title/${OTHER}`)
  router.back()
  await wait()
  assert.equal(router.page.value, library)
  assert.equal(router.memoryOf(router.page.value.key).top, 1200)
  assert.equal(router.canGoBack.value, true)
})
test('Back closes what lies over the page first', async () => {
  const under = router.page.value
  let closed = 0
  router.addLayer('player', () => { closed++ })
  router.back()
  await wait()
  assert.equal(closed, 1)
  assert.equal(router.page.value, under)
  // Opening a page from within the player leaves the player, and Back then doesn't lead into it again.
  router.addLayer('player', () => { closed++ })
  router.open({ page: 'search' })
  await wait(20)
  assert.equal(closed, 2)
  assert.deepEqual(router.route.value, { page: 'search' })
  router.back()
  await wait()
  assert.equal(router.page.value, under)
})
test('a link that someone follows opens a page of its own', async () => {
  follow(`#/title/${ID}`)
  assert.deepEqual(router.route.value, { page: 'title', id: ID })
  router.back()
  await wait()
  assert.equal(router.route.value.page, 'library')
})
test('a page far back is made again and still knows how it was left', async () => {
  router.open({ page: 'library', id: OTHER })
  await wait()
  const { key } = router.page.value
  router.remember(key, { top: 900 })
  const pages = '12345678'.split('').map((one) => one.repeat(32))
  for (const id of pages) { router.open({ page: 'title', id }); await wait() }
  assert.ok(!router.pages.value.some((one) => one.key === key), 'it was still there')
  for (const _ of pages) { router.back(); await wait() }
  assert.deepEqual(router.route.value, { page: 'library', id: OTHER })
  assert.equal(router.memoryOf(router.page.value.key).top, 900)
  assert.equal(new Set(router.pages.value.map((one) => one.key)).size, router.pages.value.length)
})
test("Forward doesn't stop at something that was closed", async () => {
  const under = router.page.value
  router.addLayer('player', () => {})
  router.back()
  await wait()
  history.forward()
  await wait(20)
  assert.equal(router.page.value, under)
  router.addLayer('player', () => { closed = true })
  let closed = false
  router.back()
  await wait()
  assert.ok(closed, 'the first Back did nothing')
})
test('Back leaves nothing of someone else, also from the sign-in page', async () => {
  router.open({ page: 'search' })
  await wait()
  const { key } = router.page.value
  router.remember(key, { words: 'secret' })
  router.open({ page: 'settings' })
  await wait()
  router.addLayer('sign-in', () => {})
  router.restart()
  assert.deepEqual(router.pages.value.map((one) => one.route), [{ page: 'home' }])
  await wait(20)
  assert.equal(entries[current].hash, '#/')
  assert.equal(entries[current].state.layer, 0)
  // Further back were their pages, and what they typed.
  router.back()
  await wait()
  assert.deepEqual([router.route.value, entries[current].hash], [{ page: 'home' }, '#/'])
  assert.notEqual(router.page.value.key, key)
  assert.deepEqual([router.memoryOf(key), router.memoryOf(router.page.value.key)], [{}, {}])
  // The next person's own pages are there like always.
  router.open({ page: 'library', id: ID })
  await wait()
  router.open({ page: 'title', id: OTHER })
  await wait()
  router.back()
  await wait()
  assert.deepEqual(router.route.value, { page: 'library', id: ID })
})
