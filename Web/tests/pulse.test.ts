import assert from 'node:assert/strict'
import { test } from 'node:test'
import { Pulse } from '../src/player/pulse'

const made = () => { const pulse = new Pulse(); pulse.reset(0); return pulse }

test('A film that goes on moves', () => {
  const pulse = made()
  for (let now = 0; now < 5000; now += 250) assert.equal(pulse.look({ time: 10 + now / 1000, loaded: 40, isRunning: true }, now), 'moves')
})

test('A film that stands still shows it after a second, and moves again at once', () => {
  const pulse = made()
  pulse.look({ time: 534, loaded: 534, isRunning: true }, 0)
  assert.equal(pulse.look({ time: 534, loaded: 534, isRunning: true }, 900), 'moves')
  assert.equal(pulse.look({ time: 534, loaded: 534, isRunning: true }, 1250), 'still')
  assert.equal(pulse.look({ time: 534.2, loaded: 540, isRunning: true }, 1500), 'moves')
})

test('It is stuck only once nothing has arrived for a long while', () => {
  const pulse = made()
  pulse.look({ time: 534, loaded: 534, isRunning: true }, 0)
  assert.equal(pulse.look({ time: 534, loaded: 535, isRunning: true }, 40_000), 'still')
  assert.equal(pulse.look({ time: 534, loaded: 535, isRunning: true }, 80_000), 'still')
  assert.equal(pulse.look({ time: 534, loaded: 535, isRunning: true }, 86_000), 'stuck')
})

test('A pause is not standing still, however long it lasts', () => {
  const pulse = made()
  for (let now = 0; now < 600_000; now += 10_000) assert.equal(pulse.look({ time: 20, loaded: 60, isRunning: false }, now), 'moves')
  assert.equal(pulse.look({ time: 20, loaded: 60, isRunning: true }, 590_250), 'moves')
})
