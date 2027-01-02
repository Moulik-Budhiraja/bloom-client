import { tell } from './setup'
import assert from 'node:assert/strict'
import { test, type TestContext } from 'node:test'
import { controls } from '../src/player/controls'
import { change, settings } from '../src/state/preferences'
import { playback } from '../src/player/playback'
import { followFingers } from '../src/player/touch'

function player(t: TestContext, width = 400, height = 800) {
  const listeners = new Map<string, (event: unknown) => void>()
  const parentElement = { querySelector: () => ({ style: {} }), addEventListener: listeners.set.bind(listeners), removeEventListener: listeners.delete.bind(listeners) }
  const surface = { parentElement, clientWidth: width, clientHeight: height, setPointerCapture() {} }
  const stop = followFingers(surface as unknown as HTMLElement)
  playback.showsPlayer.value = true
  controls.reset()
  t.after(() => { stop(); controls.hide(); controls.isLocked.value = false; playback.stop() })
  const point = (type: string, x: number, y: number, time = 0, on = 'picture', id = 1, pointerType = 'touch') => {
    const target = on === 'picture' ? surface : { closest: (selector: string) => selector.includes(on) ? { setPointerCapture() {} } : null }
    const event = { type, target, clientX: x, clientY: y, pointerId: id, isPrimary: id === 1, pointerType, timeStamp: time }
    tell(type, event)
    listeners.get(type)!(event)
  }
  return point
}

const clicked = () => {
  const click = Object.assign(new Event('click', { cancelable: true }), { detail: 1 })
  tell('click', click)
  return !click.defaultPrevented
}

test('a downward swipe closes on release with the controls hidden, even on a live channel', (t) => {
  const point = player(t)
  playback.queue.value = [{ key: 1, item: { Id: 'live', Type: 'TvChannel' } }]
  controls.hide()
  point('pointerdown', 200, 400)
  point('pointermove', 216, 530, 270)
  assert.equal(playback.showsPlayer.value, true)
  assert.equal(controls.isScrubbing.value, false)
  point('pointerup', 220, 540, 300)
  assert.equal(playback.showsPlayer.value, false)
  assert.equal(playback.isActive.value, false)
})

for (const on of ['.center', '.start']) test(`a tap on ${on} clicks, a short drag cancels the tap and a flick closes`, (t) => {
  const point = player(t, 800, 400)
  point('pointerdown', 400, 200, 0, on)
  point('pointerup', 400, 203, 40, on)
  assert.equal(clicked(), true)
  point('pointerdown', 400, 200, 0, on)
  point('pointermove', 400, 235, 90, on)
  point('pointerup', 400, 240, 200, on)
  assert.equal(clicked(), false)
  assert.equal(playback.showsPlayer.value, true)
  point('pointerdown', 400, 200, 0, on)
  point('pointerup', 400, 240, 45, on)
  assert.equal(clicked(), false)
  assert.equal(playback.showsPlayer.value, false)
})

test('a center tap still brings up the controls, and a quick drag too short to close leaves them there', (t) => {
  const point = player(t)
  controls.hide()
  point('pointerdown', 200, 400)
  point('pointerup', 201, 400, 50)
  assert.equal(controls.isVisible.value, true)
  assert.equal(clicked(), false)
  point('pointerdown', 200, 400)
  point('pointerup', 200, 425, 30)
  assert.equal(controls.isVisible.value, true)
  assert.equal(playback.showsPlayer.value, true)
})

test('side, upward, diagonal, reversed and cancelled drags leave the player open', (t) => {
  const point = player(t)
  for (const [x, y, dx, dy, endY] of [[40, 400, 0, 140, 140], [200, 15, 0, 140, 140], [200, 400, 0, -140, -140], [200, 400, 130, 140, 140], [200, 400, 0, 200, 135]]) {
    point('pointerdown', x, y)
    point('pointermove', x + dx, y + dy, 160)
    point('pointerup', x + dx, y + endY, 250)
    assert.equal(playback.showsPlayer.value, true)
  }
  point('pointerdown', 200, 400)
  point('pointermove', 200, 550, 100)
  point('pointercancel', 200, 560, 150)
  assert.equal(playback.showsPlayer.value, true)
})

test('other controls, locks, questions and the mouse keep their own gestures', (t) => {
  const point = player(t)
  const drag = (on = 'picture', pointer = 'touch') => {
    point('pointerdown', 200, 400, 0, on, 1, pointer)
    point('pointermove', 200, 520, 150, on, 1, pointer)
    point('pointerup', 200, 540, 200, on, 1, pointer)
    assert.equal(playback.showsPlayer.value, true)
  }
  drag('.timeline')
  drag('picture', 'mouse')
  controls.isLocked.value = true
  drag()
  controls.isLocked.value = false
  controls.open('more')
  drag()
  controls.close()
  playback.asksStillWatching.value = true
  drag()
})

test('a second finger turns a swipe into a pinch and sideways movement still scrubs', (t) => {
  const point = player(t)
  point('pointerdown', 200, 400)
  point('pointermove', 200, 430)
  point('pointerdown', 250, 430, 30, 'picture', 2)
  point('pointermove', 200, 550, 100)
  point('pointerup', 250, 430, 130, 'picture', 2)
  point('pointerup', 200, 570, 150)
  assert.equal(playback.fit.value, 'fill')
  playback.item.value = { Id: 'film', RunTimeTicks: 600_000_000 }
  point('pointerdown', 200, 400)
  point('pointermove', 250, 410, 50)
  assert.equal(controls.isScrubbing.value, true)
  point('pointerup', 250, 540, 150)
  assert.equal(controls.isScrubbing.value, false)
  assert.equal(playback.showsPlayer.value, true)
})

test('what another device asks for doesn’t bring up the controls', (t) => {
  player(t)
  controls.hide()
  controls.steered()
  controls.paused()
  assert.equal(controls.isVisible.value, false)
  // The next episode comes on.
  controls.reset()
  assert.equal(controls.isVisible.value, false)
  // Later on a pause does.
  const now = performance.now()
  t.mock.method(performance, 'now', () => now + 5000)
  controls.paused()
  assert.equal(controls.isVisible.value, true)
})


test('the sides dim the picture and adjust volume unless gestures are off or locked', (t) => {
  const point = player(t)
  const before = settings.value
  t.after(() => { settings.value = before })
  change({ slidesLevels: true, volume: 100 })
  const swipe = (x: number) => {
    point('pointerdown', x, 400)
    point('pointermove', x, 490)
    point('pointerup', x, 490)
  }
  swipe(60)
  assert.equal(controls.flashed.value?.text, 'Brightness 70%')
  assert.equal(settings.value.volume, 100)
  swipe(360)
  assert.equal(settings.value.volume, 70)
  assert.equal(playback.showsPlayer.value, true)
  change({ slidesLevels: false })
  swipe(360)
  assert.equal(settings.value.volume, 70)
  change({ slidesLevels: true })
  controls.isLocked.value = true
  swipe(360)
  assert.equal(settings.value.volume, 70)
})
