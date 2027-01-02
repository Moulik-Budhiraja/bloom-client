import './setup'
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { Client } from '../src/api/client'
import { client } from '../src/state/accounts'
import { openSubtitleFile } from '../src/player/captions'
import { openedFile, pressKey, showsFile } from '../src/player/controls'
import { playback } from '../src/player/playback'

const press = (key: string, shiftKey = false) => pressKey({ key, shiftKey } as KeyboardEvent)

test('C toggles an opened file without losing it until a different track, title or account replaces it', () => {
  client.value = new Client('token', 'one')
  playback.item.value = { Id: 'movie', Type: 'Movie' }
  playback.source.value = { Id: 'version', MediaStreams: [{ Type: 'Subtitle', Codec: 'srt', Index: 2 }] }
  playback.subtitleIndex.value = 2
  const file = new File(['1\n00:00:00,000 --> 00:00:01,500\nHello'], 'local.srt')
  openSubtitleFile(file)
  assert.equal(playback.subtitleIndex.value, null)
  const url = openedFile.value!.url
  assert.ok(showsFile.value)
  assert.ok(press('c'))
  assert.equal(showsFile.peek(), false)
  assert.ok(press('C'))
  assert.equal(showsFile.peek(), true)
  assert.equal(openedFile.value!.url, url)
  playback.selectSubtitle(2)
  assert.equal(openedFile.peek(), null)
  openSubtitleFile(file)
  playback.item.value = { Id: 'other', Type: 'Movie' }
  assert.equal(openedFile.peek(), null)
  openSubtitleFile(file)
  client.value = new Client('token', 'two')
  assert.equal(openedFile.peek(), null)
})

test('shifted punctuation changes speed with either keyboard event spelling', () => {
  playback.setSpeed(1)
  for (const key of ['.', '>']) assert.ok(press(key, true))
  assert.equal(playback.speed.value, 1.5)
  for (const key of [',', '<']) assert.ok(press(key, true))
  assert.equal(playback.speed.value, 1)
})

test('a .sub file opened in a different account while still reading is discarded', async () => {
  client.value = new Client('token', 'one')
  await openSubtitleFile(new File(['{0}{50}Current'], 'text.SUB'))
  assert.equal(openedFile.peek()?.codec, 'sub')
  const later = openSubtitleFile(new File(['{0}{50}Stale'], 'stale.sub'))
  client.value = new Client('token', 'two')
  await later
  assert.equal(openedFile.peek(), null)
})
