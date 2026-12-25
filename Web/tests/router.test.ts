import { current, entries, follow, wait } from './setup'
import assert from 'node:assert/strict'
import { test } from 'node:test'
import * as router from '../src/state/router'

const ID = '0123456789abcdef0123456789abcdef', OTHER = 'fedcba9876543210fedcba9876543210'

test('every page has an address that leads back to it', () => {
  const all: router.Route[] = [{ page: 'home' }, { page: 'search' }, { page: 'settings' }, { page: 'title', id: ID }, { page: 'library', id: ID }, { page: 'genre', id: ID, library: OTHER }]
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
  library.scroll = 1200
  router.open({ page: 'title', id: OTHER })
  await wait()
  assert.equal(entries[current].hash, `#/title/${OTHER}`)
  router.back()
  await wait()
  assert.equal(router.page.value, library)
  assert.equal(router.page.value.scroll, 1200)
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
