import test from 'node:test'
import assert from 'node:assert/strict'
import './setup.mjs'
import { isHidden, isLocal, prefs, ratesIncluding, refreshPreferences, refused, setLocal, setPref, step, usePreferences, usual, usualRate } from '../src/preferences.js'
import { read, write } from '../src/store.js'
import { Client } from '../src/api.js'

const entry = (value, updated = 1) => ({ value: JSON.stringify(value), updated })
const account = (user, server = 'one') => ({ base: 'http://server', server, user })
const server = (state = {}, configuration) => Object.assign({
  state, sent: [],
  async settings() { return structuredClone(this.state) },
  async saveSettings(value) { this.sent.push(structuredClone(value)); this.state = structuredClone(value) },
}, configuration && {
  configuration, saved: [],
  async me() { return { Configuration: structuredClone(this.configuration) } },
  async saveConfiguration(value) { this.saved.push(structuredClone(value)); this.configuration = structuredClone(value) },
})
const plain = { PlayDefaultAudioTrack: true, SubtitleMode: 'Default', DisplayMissingEpisodes: false, RememberAudioSelections: true, RememberSubtitleSelections: true, SubtitleLanguagePreference: null, AudioLanguagePreference: null, HidePlayedInLatest: true }

test('the first account inherits what the TV had before accounts, only where nobody has set a value', async () => {
  write('prefs', { next: false, posters: 2, subtitleSize: 1, intros: 'never', subtitles: 'always', subtitleLanguage: 'eng' })
  const client = server({ cardSize: entry(80, 0), textSize: entry(105) }, plain)
  await usePreferences(account('first'), client)
  assert.equal(read('prefs'), null)
  assert.deepEqual([prefs.cardSize, prefs.textSize, prefs.playNext], [80, 105, false])
  const ignored = entry('ignore', 0)
  assert.deepEqual(client.state, { cardSize: entry(80, 0), textSize: entry(105), playNext: entry(false, 0), 'segmentActions.Intro': ignored, 'segmentActions.Recap': ignored, 'segmentActions.Preview': ignored, 'segmentActions.Commercial': ignored })
  // Its subtitles stay the TV's own. The account may have others for everything else.
  assert.deepEqual([prefs.SubtitleMode, prefs.SubtitleLanguagePreference, isLocal('SubtitleMode'), isLocal('SubtitleLanguagePreference')], ['Always', 'eng', true, true])
  assert.deepEqual([client.configuration, client.saved], [plain, []])
  const next = server({}, plain)
  await usePreferences(account('second'), next)
  assert.deepEqual([prefs.playNext, prefs.SubtitleMode, next.sent.length], [true, 'Default', 0])
})

// As the version before this one kept it, under the same names and in its own words.
const old = (user, record) => write(`settings one/${user}`, record)

test('choices from the last version stay on this TV, whatever the account has', async () => {
  const state = { cardSize: entry(120), 'segmentActions.Intro': entry('skip'), 'tv.subtitles': entry('always'), 'tv.subtitleLanguage': entry('fre'), 'tv.audioLanguage': entry('jpn') }
  old('before', { shared: state, local: { subtitleSize: 3, posters: 0, intros: 'never', bitrate: 10, next: false, subtitles: 'off' } })
  const client = server(state, { ...plain, SubtitleMode: 'Smart', AudioLanguagePreference: 'eng' })
  await usePreferences(account('before'), client)
  assert.deepEqual([prefs.subtitleSize, prefs.cardSize, prefs.playNext, prefs.homeBitrate, prefs.awayBitrate], [150, 80, false, 10000000, 10000000])
  // It was one setting for everything but the credits.
  assert.deepEqual(['Intro', 'Recap', 'Preview', 'Commercial', 'Outro'].map((x) => prefs[`segmentActions.${x}`]), ['ignore', 'ignore', 'ignore', 'ignore', 'ask'])
  assert.deepEqual([prefs.SubtitleMode, prefs.SubtitleLanguagePreference, prefs.AudioLanguagePreference, prefs.PlayDefaultAudioTrack], ['None', 'fre', 'jpn', false])
  for (const name of ['subtitleSize', 'cardSize', 'homeBitrate', 'SubtitleMode', 'SubtitleLanguagePreference', 'AudioLanguagePreference', 'PlayDefaultAudioTrack']) assert.ok(isLocal(name), name)
  // Nothing changes for anyone else.
  assert.deepEqual([client.state, client.sent, client.saved], [state, [], []])
  // And it's the same after the TV was off.
  usePreferences(null)
  await usePreferences(account('before'), client)
  assert.deepEqual([prefs.subtitleSize, prefs.SubtitleMode, prefs.AudioLanguagePreference], [150, 'None', 'jpn'])
  setLocal('SubtitleMode', false)
  assert.equal(prefs.SubtitleMode, 'Smart')
  setLocal('cardSize', false)
  assert.equal(prefs.cardSize, 120)
})

test('what TVs shared among themselves is kept until the account is known, and follows it where it’s the same', async () => {
  const state = { 'tv.subtitles': entry('always'), 'tv.audioLanguage': entry('fre') }
  old('shared', { shared: state, local: {} })
  const offline = { async settings() { throw Error('offline') }, async me() { throw Error('offline') } }
  await usePreferences(account('shared'), offline)
  assert.deepEqual([prefs.SubtitleMode, prefs.AudioLanguagePreference], ['Always', 'fre'])
  usePreferences(null)
  const client = server(state, { ...plain, SubtitleMode: 'Always' })
  await usePreferences(account('shared'), client)
  assert.deepEqual([prefs.SubtitleMode, isLocal('SubtitleMode'), prefs.AudioLanguagePreference, isLocal('AudioLanguagePreference')], ['Always', false, 'fre', true])
  assert.deepEqual(client.state, state)
  // A TV that never had that version goes by the account, and leaves them for those that still do.
  const fresh = server(state, { ...plain, SubtitleMode: 'None' })
  await usePreferences(account('fresh'), fresh)
  assert.deepEqual([prefs.SubtitleMode, prefs.AudioLanguagePreference, isLocal('SubtitleMode')], ['None', '', false])
  assert.deepEqual([fresh.state, fresh.sent], [state, []])
})

test('exact values from other devices count here, and what this TV doesn’t know stays', async () => {
  const state = { cardSize: entry(140), subtitleSize: entry(119), homeBitrate: entry(1500000), 'segmentActions.Outro': entry('skip'), homeSections: entry(['liveTV', 'resumeAudio']), holdSpeed: entry(3), 'hiddenLibraries.abc': entry(true), 'requests.x': entry({ a: 1 }) }
  const client = server(state)
  await usePreferences(account('tv'), client)
  assert.deepEqual([prefs.cardSize, prefs.subtitleSize, prefs.homeBitrate, prefs['segmentActions.Outro'], prefs.homeSections], [140, 119, 1500000, 'skip', ['liveTV', 'resumeAudio']])
  assert.deepEqual([isHidden({ Id: 'abc' }), isHidden({ Id: 'other' })], [true, false])
  assert.equal(client.sent.length, 0)
  setPref('playNext', false)
  setPref('hiddenLibraries.abc', false)
  await refreshPreferences()
  assert.deepEqual(client.state, { ...state, playNext: entry(false, client.state.playNext.updated), 'hiddenLibraries.abc': entry(false, client.state['hiddenLibraries.abc'].updated) })
  assert.ok(client.state.playNext.updated > 1)
})

test('steps go to whole ones from wherever an older choice was, and stop at the ends', async () => {
  await usePreferences(account('steps'), server({ subtitleSize: entry(119), subtitlePosition: entry(0), cardSize: entry(180) }))
  assert.deepEqual([step('subtitleSize', 1), step('subtitleSize', -1), step('subtitlePosition', -1), step('subtitlePosition', 1), step('cardSize', 1), step('cardSize', -1)], [120, 110, 0, 4, 180, 170])
})

test('each TV override survives relaunch and follows later shared edits only after reset', async () => {
  const client = server({ playNext: entry(false), subtitleSize: entry(120) }), user = account('local')
  await usePreferences(user, client)
  setLocal('playNext', true)
  setLocal('subtitleSize', true)
  setPref('subtitleSize', 150)
  assert.equal(isLocal('playNext'), true)
  assert.equal(client.sent.length, 0)
  usePreferences(null)
  assert.equal(isLocal('playNext'), false)
  assert.equal(prefs.playNext, true)
  client.state.playNext = entry(true, 2)
  client.state.subtitleSize = entry(80, 2)
  await usePreferences(user, client)
  assert.equal(prefs.playNext, false)
  assert.equal(prefs.subtitleSize, 150)
  setLocal('playNext', false)
  assert.equal(prefs.playNext, true)
  assert.equal(prefs.subtitleSize, 150)
  setLocal('subtitleSize', false)
  await refreshPreferences()
  assert.equal(prefs.subtitleSize, 80)
  assert.equal(client.sent.length, 0)
  setLocal('cardSize', true)
  setPref('cardSize', 120)
  setLocal('cardSize', false)
  await refreshPreferences()
  assert.equal(prefs.cardSize, 100)
  assert.equal(client.sent.length, 0)
})

test('offline updates survive a restart, merge by key and stay with the same server and user', async () => {
  const client = server(), offline = { async settings() { throw Error('offline') } }
  await usePreferences(account('offline'), offline)
  setPref('playNext', false)
  setPref('cardSize', 80)
  setLocal('subtitleSize', true)
  setPref('subtitleSize', 150)
  await refreshPreferences()
  usePreferences(null)
  await usePreferences(account('offline', 'two'), client)
  assert.equal(prefs.cardSize, 100)
  assert.equal(isLocal('subtitleSize'), false)
  assert.equal(client.sent.length, 0)
  client.state = { cardSize: entry(120, Date.now() + 1000), 'segmentActions.Intro': entry('skip') }
  await usePreferences(account('offline'), client)
  assert.deepEqual([prefs.playNext, prefs.subtitleSize, prefs.cardSize, prefs['segmentActions.Intro']], [false, 150, 120, 'skip'])
  assert.equal(client.sent.length, 1)
  assert.equal(client.state.playNext.value, 'false')
  assert.equal(client.state.subtitleSize, undefined)
})

test('edits made during a write reach the server and a late read cannot cross accounts', async () => {
  let resume, posted
  const firstPost = new Promise((resolve) => { posted = resolve })
  const client = server(), save = client.saveSettings.bind(client)
  client.saveSettings = async (value) => {
    if (!client.sent.length) { posted(); await new Promise((resolve) => { resume = resolve }) }
    await save(value)
  }
  await usePreferences(account('many'), client)
  setPref('playNext', false)
  await firstPost
  setPref('playNext', true)
  setPref('subtitleSize', 80)
  resume()
  await refreshPreferences()
  assert.equal(client.sent.length, 2)
  assert.equal(client.state.playNext.value, 'true')
  assert.equal(client.state.subtitleSize.value, '80')
  const pending = usePreferences(account('late'), { settings: () => new Promise((resolve) => { resume = resolve }) })
  await Promise.resolve()
  const newer = server()
  await usePreferences(account('current'), newer)
  resume({ playNext: entry(false, 700) })
  await pending
  assert.equal(prefs.playNext, true)
  assert.equal(newer.sent.length, 0)
})

test('invalid settings cannot change the TV or erase unrelated values', async () => {
  const invalid = { subtitleSize: entry(1000), playNext: entry('yes'), cardSize: entry(-1), 'segmentActions.Intro': entry('skip', -1), 'tv.audioLanguage': entry('bogus'), homeSections: entry(['latest', 'latest']), subtitleColor: entry('red'), subtitleFont: entry('Comic Sans'), skipBack: entry(7), SubtitleMode: entry('Always') }
  const client = server(invalid, plain)
  await usePreferences(account('invalid'), client)
  for (const name of Object.keys(usual)) assert.deepEqual(prefs[name], usual[name], name)
  assert.deepEqual([prefs.SubtitleMode, prefs.AudioLanguagePreference], ['Default', ''])
  setPref('homeBitrate', 10000000)
  await refreshPreferences()
  assert.deepEqual(client.state, { ...invalid, homeBitrate: entry(10000000, client.state.homeBitrate.updated) })
  client.state = []
  setPref('homeBitrate', 20000000)
  await refreshPreferences()
  assert.equal(client.sent.length, 1)
})

test('settings use their own display preferences and never replace a broken response', async () => {
  const requests = []
  let value = '{'
  globalThis.fetch = async (url, { method, body }) => {
    if (url.includes('bloomsettings')) requests.push({ url, method, body: body && JSON.parse(body) })
    return { ok: true, text: async () => method === 'GET' ? JSON.stringify({ CustomPrefs: { bloom: value } }) : '' }
  }
  const user = account('api')
  await usePreferences(user, new Client(user))
  setPref('playNext', false)
  await refreshPreferences()
  assert.deepEqual(requests.map((x) => x.method), ['GET', 'GET'])
  value = '{}'
  await refreshPreferences()
  assert.deepEqual(requests.map((x) => x.method), ['GET', 'GET', 'GET', 'POST'])
  assert.ok(requests.every((x) => x.url === 'http://server/DisplayPreferences/bloomsettings?userId=api&client=Bloom'))
  const body = requests.at(-1).body
  assert.equal(body.Client, 'Bloom')
  assert.equal(JSON.parse(body.CustomPrefs.bloom).playNext.value, 'false')
})

// What the server itself keeps

const until = async (is) => { for (let i = 0; i < 200 && !is(); i++) await new Promise((resolve) => setTimeout(resolve, 2)); assert.ok(is()) }

test('languages and subtitles are the account’s, and what others changed meanwhile isn’t undone', async () => {
  const client = server({}, plain), told = []
  await usePreferences(account('servers'), client, (keys) => told.push(...keys))
  client.configuration.HidePlayedInLatest = false
  setPref('SubtitleMode', 'Smart')
  setPref('AudioLanguagePreference', 'jpn')
  // It counts at once.
  assert.deepEqual([prefs.SubtitleMode, prefs.AudioLanguagePreference, told], ['Smart', 'jpn', ['SubtitleMode', 'AudioLanguagePreference']])
  await until(() => client.configuration.AudioLanguagePreference === 'jpn')
  assert.deepEqual(client.configuration, { ...plain, HidePlayedInLatest: false, SubtitleMode: 'Smart', AudioLanguagePreference: 'jpn' })
  setPref('AudioLanguagePreference', '')
  await until(() => client.configuration.AudioLanguagePreference === null)
  // None of it goes into the shared document, where nobody would look for it.
  assert.deepEqual(client.state, {})
  client.configuration.SubtitleMode = 'None'
  await refreshPreferences()
  assert.equal(prefs.SubtitleMode, 'None')
})

test('a choice the server refuses is taken back, and someone hears of it', async (t) => {
  const client = server({}, plain), said = []
  refused.tell = (words) => said.push(words)
  t.after(() => { refused.tell = null })
  await usePreferences(account('refused'), client)
  client.saveConfiguration = async () => { throw Error('no') }
  setPref('PlayDefaultAudioTrack', false)
  assert.equal(prefs.PlayDefaultAudioTrack, false)
  await until(() => said.length)
  assert.deepEqual([prefs.PlayDefaultAudioTrack, said], [true, ['The server didn’t save that.']])
  // On this TV alone nobody has to be asked.
  setLocal('PlayDefaultAudioTrack', true)
  setPref('PlayDefaultAudioTrack', false)
  assert.deepEqual([prefs.PlayDefaultAudioTrack, said.length], [false, 1])
})

test('there’s a rate for home and one for elsewhere', async () => {
  const client = server({ homeBitrate: entry(0), awayBitrate: entry(3000000) })
  let isHome = true
  client.isAtHome = async () => isHome
  await usePreferences(account('rates'), client)
  assert.equal(usualRate(), 0)
  isHome = false
  await refreshPreferences()
  assert.equal(usualRate(), 3000000)
  client.isAtHome = async () => { throw Error('offline') }
  await refreshPreferences()
  assert.equal(usualRate(), 3000000)
  assert.deepEqual(ratesIncluding(3000000).map((x) => x[1]), ['Original', '40 Mbps', '20 Mbps', '10 Mbps', '5 Mbps', '3 Mbps', '2 Mbps'])
})
