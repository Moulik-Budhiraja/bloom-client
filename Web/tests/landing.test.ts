import assert from 'node:assert/strict'
import { test } from 'node:test'
import { Landing } from '../src/player/landing'

test('only a nearby frame can replace the target and going back prefers earlier pictures', () => {
  const keys = new Landing(Float64Array.of(11.5, 17.9, 21.5, 27.9, 34.1, 57, 110))
  assert.equal(keys.skip(0, 10, 120, 0).place, 11.5)
  assert.equal(keys.skip(30, -10, 120, 5000).place, 20)
  assert.equal(keys.skip(0, 30, 120, 10000).place, 27.9)
  assert.equal(keys.skip(0, 60, 120, 15000).place, 57)
  assert.equal(keys.skip(50, 60, 120, 20000).place, 110)
  assert.equal(keys.skip(57, 60, 120, 25000).place, 117)
  assert.equal(keys.skip(0, -10, 120, 30000).place, 0)
})

test('a run of skips makes up the difference even on a change of direction', () => {
  const keys = new Landing(Float64Array.of(8, 18, 29, 42, 53, 70))
  let at = 0
  for (const [i, place] of [8, 18, 29, 42, 50].entries()) {
    const next = keys.skip(at, 10, 500, i * 200)
    assert.equal(next.place, place)
    at = next.place
  }
  assert.equal(keys.skip(at, -10, 500, 1000).place, 40)
  assert.deepEqual(keys.skip(0, 10, 500, 1200), { place: 8, next: 18 })
  assert.equal(keys.skip(8, 10, 500, 1600).place, 18)
  keys.reset()
  assert.equal(keys.skip(18, -10, 500, 1800).place, 8)
})
