import { kept, serve, tell, until } from './setup'
import assert from 'node:assert/strict'
import { beforeEach, test } from 'node:test'
import { Client } from '../src/api/client'
import { client } from '../src/state/accounts'
import { change, followOtherTabs, isLocal, refreshSettings, setScope, settings, usual } from '../src/state/preferences'

test('a video that is muted in one tab leaves the music in another as loud as it was', () => {
  followOtherTabs()
  change({ volume: 80, muted: false })
  kept.set('bloom.settings', JSON.stringify({ ...settings.value, volume: 30, muted: true, cardSize: 120 }))
  tell('storage', { key: 'bloom.settings' })
  assert.deepEqual([settings.value.volume, settings.value.muted, settings.value.cardSize], [80, false, 120])
})

type Shared = Record<string, { value: string; updated: number }>
const entry = (value: unknown, updated = 1) => ({ value: JSON.stringify(value), updated })
const open = (user = 'ada') => { client.value = new Client('test', user); return refreshSettings() }
const found = (settings: Shared) => ({ CustomPrefs: { bloom: JSON.stringify(settings), tvhome: null } })
let remote: Shared, sent: Shared[], offline: boolean

beforeEach(async () => {
  client.value = null
  await refreshSettings()
  settings.value = usual
  kept.clear()
  remote = {}; sent = []; offline = false
  serve(({ path, query, method, body }) => {
    if (offline) return new Response(null, { status: 503 })
    if (path !== '/DisplayPreferences/bloomsettings' || query.get('client') !== 'Bloom' || !query.get('userId')) return
    if (method === 'POST') { remote = JSON.parse(body.CustomPrefs.bloom); sent.push(remote) }
    return found(remote)
  })
})

test('the first account inherits only non-default choices and the server wins ties', async () => {
  kept.set('bloom.settings', JSON.stringify({ ...usual, cardSize: 120, showsNames: false, volume: 26, speed: 1.5, hiddenLibraries: ['ada/movies', 'leo/music'], lastLibrary: { ada: 'tv' } }))
  remote = { cardSize: entry(90, 0), renderer: entry('metal') }
  await open()
  assert.equal(settings.value.cardSize, 90)
  assert.deepEqual(settings.value.hiddenLibraries, ['ada/movies'])
  assert.deepEqual(sent, [{ cardSize: entry(90, 0), renderer: entry('metal'), showsNames: entry(false, 0), 'hiddenLibraries.movies': entry(true, 0) }])
  remote = {}
  await open('leo')
  assert.deepEqual(remote, { 'hiddenLibraries.music': entry(true, 0) })
  assert.equal(settings.value.showsNames, true)
  assert.deepEqual(settings.value.hiddenLibraries, ['leo/music'])
})

test('local values survive switching users and can be dropped or published independently', async () => {
  remote = { skipBack: entry(15) }
  await open()
  setScope('skipBack', 'local')
  change({ skipBack: 30 })
  await open('leo')
  assert.equal(isLocal('skipBack'), false)
  remote = { skipBack: entry(5, 2) }
  await open()
  assert.equal(settings.value.skipBack, 30)
  assert.equal(isLocal('skipBack'), true)
  setScope('skipBack', 'shared')
  await refreshSettings()
  assert.equal(settings.value.skipBack, 5)
  assert.equal(sent.length, 0)
  setScope('skipBack', 'local')
  change({ skipBack: 10 })
  setScope('skipBack', 'publish')
  await refreshSettings()
  assert.equal(isLocal('skipBack'), false)
  assert.equal(remote.skipBack.value, '10')
  assert.ok(remote.skipBack.updated > 2)
})

test('library visibility, home rows and individual segment actions have separate scopes', async () => {
  await open()
  setScope('hiddenLibraries.music', 'local')
  setScope('segmentActions.Intro', 'local')
  setScope('homeSections', 'local')
  change({ hiddenLibraries: ['ada/music', 'ada/movies'], segmentActions: { ...usual.segmentActions, Intro: 'skip', Outro: 'ignore' }, homeSections: [] })
  await refreshSettings()
  assert.deepEqual(Object.keys(remote).sort(), ['hiddenLibraries.movies', 'segmentActions.Outro'])
  remote['segmentActions.Intro'] = entry('ignore')
  remote['hiddenLibraries.tv'] = entry(true)
  await open()
  assert.deepEqual(settings.value.hiddenLibraries, ['ada/movies', 'ada/music', 'ada/tv'])
  assert.deepEqual(settings.value.homeSections, [])
  assert.equal(settings.value.segmentActions.Intro, 'skip')
  setScope('segmentActions.Intro', 'shared')
  setScope('homeSections', 'shared')
  await refreshSettings()
  assert.equal(settings.value.segmentActions.Intro, 'ignore')
  assert.deepEqual(settings.value.homeSections, usual.homeSections)
})

test('offline edits survive a restart and merge with newer values from other devices', async () => {
  offline = true
  await open()
  change({ subtitleSize: 150, playNext: false, muted: true, volume: 42, speed: 2, lastLibrary: { ada: 'movies' } })
  await refreshSettings()
  await open()
  assert.equal(settings.value.subtitleSize, 150)
  remote = { playNext: entry(true, Date.now() + 500), homeBitrate: entry(5000000), 'tv.subtitles': entry('off') }
  offline = false
  await refreshSettings()
  assert.equal(settings.value.playNext, true)
  assert.equal(settings.value.homeBitrate, 5000000)
  assert.equal(remote.subtitleSize.value, '150')
  assert.deepEqual(Object.keys(remote).sort(), ['homeBitrate', 'playNext', 'subtitleSize', 'tv.subtitles'])
  assert.deepEqual([settings.value.volume, settings.value.muted, settings.value.speed], [42, true, 2])
})

test('another tab only updates the active account and local values are never uploaded', async () => {
  followOtherTabs()
  await open()
  kept.set('bloom.settings/ada', JSON.stringify({ local: { textSize: '125' }, shared: { playNext: entry(false) } }))
  tell('storage', { key: 'bloom.settings/ada' })
  assert.deepEqual([isLocal('textSize'), settings.value.textSize, settings.value.playNext], [true, 125, false])
  change({ textSize: 90, subtitleBold: true })
  await refreshSettings()
  assert.deepEqual(Object.keys(remote).sort(), ['playNext', 'subtitleBold'])
  await open('leo')
  tell('storage', { key: 'bloom.settings/ada' })
  assert.equal(settings.value.textSize, 100)
})

test('unusable values and player state from the server are ignored without discarding unknown settings', async () => {
  remote = { cardSize: entry(-100), subtitleSize: entry('100'), homeSections: entry(['latest', 'latest']), skipForward: entry(11), volume: entry(0), muted: entry(true), subtitleBold: entry(true), hdr: { value: 'bad JSON', updated: 2 }, textSize: entry(90, -1) }
  const before = { ...remote }
  await open()
  assert.deepEqual(settings.value, { ...usual, subtitleBold: true })
  change({ playNext: false })
  await refreshSettings()
  assert.deepEqual(remote, { ...before, playNext: entry(false, remote.playNext.updated) })
  change({ hdr: 'off' })
  await refreshSettings()
  assert.equal(sent.at(-1)?.hdr.value, '"off"')
})

test('a late reply for a previous account cannot overwrite a new one', async () => {
  let finish!: (answer: unknown) => void
  serve(({ query }) => query.get('userId') === 'ada' ? new Promise((resolve) => { finish = resolve }) : found({ skipForward: entry(15) }))
  const first = open()
  await open('leo')
  finish(found({ skipForward: entry(60) }))
  await first
  assert.equal(settings.value.skipForward, 15)
})

test('an edit while saving is sent after the first one finishes', async () => {
  let finish!: () => void
  serve(async ({ method, body }) => {
    if (method === 'POST') {
      remote = JSON.parse(body.CustomPrefs.bloom)
      sent.push(remote)
      if (sent.length === 1) await new Promise<void>((resolve) => { finish = resolve })
    }
    return found(remote)
  })
  await open()
  change({ textSize: 110 })
  await until(() => sent.length === 1)
  change({ textSize: 115 })
  finish()
  await refreshSettings()
  assert.deepEqual(sent.map((one) => one.textSize.value), ['110', '115'])
})
