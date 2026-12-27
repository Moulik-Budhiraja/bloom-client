import './setup'
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { GroupClock } from '../src/player/group-clock'

const start = Date.parse('2026-12-20T01:30:00Z')
const reply = (received: number, sent: number) => ({
  RequestReceptionTime: new Date(start + received).toISOString(),
  ResponseTransmissionTime: new Date(start + sent).toISOString(),
})

test('the common clock excludes time spent on the server and ignores a slow round trip', (t) => {
  let now = 1000
  t.mock.method(performance, 'now', () => now)
  const group = new GroupClock()
  group.observe(start + 993)
  assert.equal(group.now(), start + 993)
  assert.equal(group.measure(900, 1000, reply(910, 990)), 10)
  now += 500
  group.observe(start + 1200)
  group.measure(1100, 1500, reply(1450, 1450))
  assert.equal(group.now(), start + now)
  t.mock.method(Date, 'now', () => start - 60_000)
  now += 50
  assert.equal(group.now(), start + now)
})

test('a malformed reply cannot move the clock and fresh samples replace those from before sleep', (t) => {
  t.mock.method(performance, 'now', () => 3500)
  const group = new GroupClock()
  group.measure(0, 2, reply(1, 1))
  assert.equal(group.measure(10, 20, reply(12, 11)), undefined)
  assert.equal(group.measure(100, 3200, reply(0, 0)), undefined)
  assert.equal(group.measure(3200, 3300, { ...reply(3210, 3230), RequestReceptionTime: 'invalid' }), undefined)
  assert.equal(group.now(), start + 3500)
  group.measure(3450, 3490, reply(63_470, 63_470))
  assert.equal(group.now(), start + 63_500)
})
