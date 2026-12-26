import { Media, until } from './setup'
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { playTheme, stopTheme } from '../src/player/theme'
import { change } from '../src/state/preferences'

const made: Media[] = []
/** An iPhone puts the volume back to what its buttons say. */
let isPhone = false
globalThis.Audio = class extends Media { constructor(url: string) { super(); this.src = url; made.push(this); if (isPhone) Object.defineProperty(this, 'volume', { get: () => 1, set() {} }) } } as never
test("one title's music ends when another's begins", async () => {
  change({ backdropMusicVolume: 40 })
  playTheme('/one')
  await until(() => made[0].volume === 0.4)
  // From one page straight to the next.
  stopTheme()
  playTheme('/two')
  await until(() => made[0].paused && made[1]?.volume === 0.4)
  assert.deepEqual([made[0].src, made[1].paused], ['', false])
  stopTheme()
  await until(() => made[1].paused)
})
test('it ends on an iPhone too, where a page has no say in the volume', async () => {
  isPhone = true
  playTheme('/three')
  await until(() => made[2] && !made[2].paused)
  stopTheme()
  await until(() => made[2].paused)
  assert.equal(made[2].src, '')
})
