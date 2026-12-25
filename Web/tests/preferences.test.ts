import { kept, tell } from './setup'
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { change, followOtherTabs, settings } from '../src/state/preferences'

test('a video that is muted in one tab leaves the music in another as loud as it was', () => {
  followOtherTabs()
  change({ volume: 80, muted: false })
  kept.set('bloom.settings', JSON.stringify({ ...settings.value, volume: 30, muted: true, cardSize: 120 }))
  tell('storage', { key: 'bloom.settings' })
  assert.deepEqual([settings.value.volume, settings.value.muted, settings.value.cardSize], [80, false, 120])
})
