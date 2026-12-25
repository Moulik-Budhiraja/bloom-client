import { Media, wait } from './setup'
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { playTheme, stopTheme } from '../src/player/theme'
import { change } from '../src/state/preferences'

const made: Media[] = []
/** An iPhone puts the volume back to what its buttons say. */
let isPhone = false
globalThis.Audio = class extends Media { constructor(url: string) { super(); this.src = url; made.push(this); if (isPhone) Object.defineProperty(this, 'volume', { get: () => 1, set() {} }) } } as never
const until = async (isSo: () => unknown) => { for (let i = 0; i < 300 && !isSo(); i++) await wait(10); assert.ok(isSo(), `it never came to ${isSo}`) }
test("one title's music ends when another's begins", async () => {
  change({ backdropMusicVolume: 40 })
  playTheme('/one')
  await wait(600)
  assert.equal(made[0].volume, 0.4)
  // From one page straight to the next.
  stopTheme()
  playTheme('/two')
  await wait(700)
  assert.deepEqual([made[0].paused, made[0].src, made[1].paused, made[1].volume], [true, '', false, 0.4])
  stopTheme()
  await wait(700)
  assert.equal(made[1].paused, true)
})
test('it ends on an iPhone too, where a page has no say in the volume', async () => {
  isPhone = true
  playTheme('/three')
  await wait(20)
  stopTheme()
  await until(() => made[2].paused)
  assert.equal(made[2].src, '')
})
