import { follow, tell, wait } from './setup'
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { accountParts } from '../src/ui/bar'
import { parse, route, startRouter } from '../src/state/router'
import { watchWrappedSeason } from '../src/wrapped/season.js'

test('Wrapped leaves the account menu and old links go home at local midnight', async (t) => {
  t.mock.timers.enable({ apis: ['Date', 'setTimeout'], now: new Date(2026, 11, 31, 23, 59, 59, 999) })
  const changes: boolean[] = [], stop = watchWrappedSeason((showing) => changes.push(showing))
  const entries = () => accountParts()[0].entries
  const wrapped = entries()[0]
  assert.deepEqual(entries().map((one) => one.title), ['Wrapped', 'Settings'])
  assert.equal(parse('#/wrapped').page, 'wrapped')
  t.mock.timers.tick(1)
  assert.deepEqual(changes, [false])
  assert.deepEqual(entries().map((one) => one.title), ['Settings'])
  assert.equal(parse('#/wrapped').page, 'home')
  wrapped.run!()
  await Promise.resolve()
  assert.equal(route.value.page, 'home')
  t.mock.timers.setTime(new Date(2027, 10, 30, 23, 59, 59, 999).getTime())
  tell('focus')
  assert.deepEqual(changes, [false])
  t.mock.timers.tick(1)
  assert.deepEqual(changes, [false, true])
  assert.equal(entries()[0].title, 'Wrapped')
  stop()
  t.mock.timers.setTime(new Date(2028, 0, 1).getTime())
  tell('focus')
  assert.deepEqual(changes, [false, true])
})

test('Forward to a December recap after midnight restores Home and its address', async (t) => {
  t.mock.timers.enable({ apis: ['Date'], now: new Date(2026, 11, 31, 23, 59, 59) })
  startRouter()
  follow('#/wrapped')
  assert.equal(route.value.page, 'wrapped')
  history.back()
  await wait()
  t.mock.timers.tick(1000)
  history.forward()
  await wait()
  assert.equal(route.value.page, 'home')
  assert.equal(location.hash, '#/')
})
