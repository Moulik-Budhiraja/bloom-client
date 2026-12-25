import { Media, wait } from './setup'
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { playTheme, stopTheme } from '../src/player/theme'
import { change } from '../src/state/preferences'

const made: Media[] = []
globalThis.Audio = class extends Media { constructor(url: string) { super(); this.src = url; made.push(this) } } as never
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
