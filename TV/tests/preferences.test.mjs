import test from 'node:test'
import assert from 'node:assert/strict'
import './setup.mjs'
import { prefs, isLocal, refreshPreferences, setLocal, setPref, usePreferences } from '../src/preferences.js'
import { read, write } from '../src/store.js'
import { Client } from '../src/api.js'

const entry = (value, updated = 1) => ({ value: JSON.stringify(value), updated })
const account = (user, server = 'one') => ({ base: 'http://server', server, user })
const server = (state = {}) => ({
  state, sent: [],
  async settings() { return structuredClone(this.state) },
  async saveSettings(value) { this.sent.push(structuredClone(value)); this.state = structuredClone(value) },
})

test('the first account inherits old choices only where nobody has set a value', async () => {
  write('prefs', { next: false, posters: 2, subtitleSize: 1, intros: 'never', subtitles: 'always', subtitleLanguage: 'eng' })
  const client = server({ cardSize: entry(80, 0), textSize: entry(105) })
  await usePreferences(account('first'), client)
  assert.equal(read('prefs'), null)
  assert.equal(prefs.posters, 0)
  assert.equal(prefs.next, false)
  assert.deepEqual(client.state, {
    cardSize: entry(80, 0), textSize: entry(105), playNext: entry(false, 0),
    'segmentActions.Intro': entry('ignore', 0), 'tv.subtitles': entry('always', 0), 'tv.subtitleLanguage': entry('eng', 0),
  })
  const next = server()
  await usePreferences(account('second'), next)
  assert.equal(prefs.next, true)
  assert.equal(prefs.subtitleLanguage, '')
  assert.equal(next.sent.length, 0)
})

test('other devices can choose exact percentages and rates even when this TV has fewer sizes', async () => {
  const state = { cardSize: entry(140), subtitleSize: entry(119), homeBitrate: entry(1500000), 'segmentActions.Intro': entry('skip'), playNext: entry(false), homeSections: entry(['liveTV']) }
  const client = server(state)
  await usePreferences(account('tv'), client)
  assert.deepEqual([prefs.posters, prefs.subtitleSize, prefs.bitrate, prefs.intros, prefs.next], [2, 2, 1.5, 'always', false])
  assert.equal(client.sent.length, 0)
  setPref('next', true)
  setPref('audioLanguage', 'fre')
  await refreshPreferences()
  assert.deepEqual(client.state, { ...state, playNext: entry(true, client.state.playNext.updated), 'tv.audioLanguage': entry('fre', client.state['tv.audioLanguage'].updated) })
  assert.ok(client.state.playNext.updated > state.playNext.updated)
  setPref('posters', 0)
  setPref('subtitleSize', 3)
  setPref('bitrate', 20)
  setPref('intros', 'never')
  await refreshPreferences()
  assert.deepEqual(['cardSize', 'subtitleSize', 'homeBitrate', 'segmentActions.Intro'].map((k) => JSON.parse(client.state[k].value)), [80, 150, 20000000, 'ignore'])
})

test('each TV override survives relaunch and follows later shared edits only after reset', async () => {
  const client = server({ playNext: entry(false), subtitleSize: entry(120) }), user = account('local')
  await usePreferences(user, client)
  setLocal('next', true)
  setLocal('subtitleSize', true)
  setPref('subtitleSize', 3)
  assert.equal(isLocal('next'), true)
  assert.equal(client.sent.length, 0)
  usePreferences(null)
  assert.equal(isLocal('next'), false)
  assert.equal(prefs.next, true)
  client.state.playNext = entry(true, 2)
  client.state.subtitleSize = entry(80, 2)
  await usePreferences(user, client)
  assert.equal(prefs.next, false)
  assert.equal(prefs.subtitleSize, 3)
  setLocal('next', false)
  assert.equal(prefs.next, true)
  assert.equal(prefs.subtitleSize, 3)
  setLocal('subtitleSize', false)
  await refreshPreferences()
  assert.equal(prefs.subtitleSize, 0)
  assert.equal(client.sent.length, 0)
  setLocal('posters', true)
  setPref('posters', 2)
  setLocal('posters', false)
  await refreshPreferences()
  assert.equal(prefs.posters, 1)
  assert.equal(client.sent.length, 0)
})

test('offline updates survive a restart, merge by key and stay with the same server and user', async () => {
  const client = server(), offline = { async settings() { throw Error('offline') } }
  await usePreferences(account('offline'), offline)
  setPref('next', false)
  setPref('posters', 0)
  setLocal('subtitleSize', true)
  setPref('subtitleSize', 3)
  await refreshPreferences()
  usePreferences(null)
  await usePreferences(account('offline', 'two'), client)
  assert.equal(prefs.posters, 1)
  assert.equal(isLocal('subtitleSize'), false)
  assert.equal(client.sent.length, 0)
  client.state = { cardSize: entry(120, Date.now() + 1000), 'segmentActions.Intro': entry('skip') }
  await usePreferences(account('offline'), client)
  assert.equal(prefs.next, false)
  assert.equal(prefs.subtitleSize, 3)
  assert.equal(prefs.posters, 2)
  assert.equal(prefs.intros, 'always')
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
  setPref('next', false)
  await firstPost
  setPref('next', true)
  setPref('subtitleSize', 0)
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
  assert.equal(prefs.next, true)
  assert.equal(newer.sent.length, 0)
})

test('invalid settings cannot change the TV or erase unrelated values', async () => {
  const invalid = { subtitleSize: entry(1000), playNext: entry('yes'), cardSize: entry(-1), 'segmentActions.Intro': entry('skip', -1), 'tv.audioLanguage': entry('bogus') }
  const client = server(invalid)
  await usePreferences(account('invalid'), client)
  assert.deepEqual([prefs.subtitleSize, prefs.next, prefs.posters, prefs.intros, prefs.audioLanguage], [1, true, 1, 'ask', ''])
  setPref('bitrate', 10)
  await refreshPreferences()
  assert.deepEqual(client.state, { ...invalid, homeBitrate: entry(10000000, client.state.homeBitrate.updated) })
  client.state = []
  setPref('bitrate', 20)
  await refreshPreferences()
  assert.equal(client.sent.length, 1)
})

test('settings use their own display preferences and never replace a broken response', async () => {
  const requests = []
  let value = '{'
  globalThis.fetch = async (url, { method, body }) => {
    requests.push({ url, method, body: body && JSON.parse(body) })
    return { ok: true, text: async () => method === 'GET' ? JSON.stringify({ CustomPrefs: { bloom: value } }) : '' }
  }
  const user = account('api')
  await usePreferences(user, new Client(user))
  setPref('next', false)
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

test('the remote can keep a setting here and restore the account value without sending the override', async () => {
  const { useAccount, start } = await import('../src/app.js')
  const { SettingsPage } = await import('../src/pages.js')
  const { Page } = await import('../src/ui.js')
  let sent = 0, state = { subtitleSize: entry(120), homeBitrate: entry(6000000) }
  globalThis.fetch = async (url, { method }) => {
    if (method !== 'GET') sent++
    const settings = url.includes('bloomsettings') ? state : {}
    return { ok: true, text: async () => JSON.stringify({ CustomPrefs: { bloom: JSON.stringify(settings) } }) }
  }
  useAccount(account('remote'))
  await refreshPreferences()
  const page = new SettingsPage()
  start(page)
  const scope = () => page.line.list.at(-1).el
  assert.ok(page.lines[7].list.find((b) => b.isOn && b.isOn()).el.firstChild.words === '6 Mbps')
  assert.equal(scope().words, 'All devices')
  page.key('right'); page.key('right'); page.key('ok')
  assert.equal(scope().words, 'This TV')
  assert.ok(scope().classList.contains('f'))
  page.key('left'); page.key('ok')
  assert.equal(prefs.subtitleSize, 3)
  state.subtitleSize = entry(80, 2)
  await refreshPreferences()
  assert.equal(prefs.subtitleSize, 3)
  page.key('right'); page.key('ok')
  await refreshPreferences()
  assert.equal(scope().words, 'All devices')
  assert.equal(prefs.subtitleSize, 0)
  assert.ok(page.line.list[0].el.classList.contains('on'))
  assert.ok(scope().classList.contains('f'))
  assert.equal(sent, 0)
  start(new Page())
  useAccount(null)
})

test('a new poster size resizes open rows and grids without moving the selection', async () => {
  const { start } = await import('../src/app.js')
  const { Grid, Page, Row, cardSize } = await import('../src/ui.js')
  const items = Array.from({ length: 20 }, (_, i) => ({ Id: String(i) }))
  const options = { shape: 'poster', draw: (item) => ({ title: item.Id, picture: null }) }
  for (const line of [new Row({ ...options, items }), new Grid(options)]) {
    const page = new Page()
    page.add(line)
    line.set(items, items.length)
    line.at = 11
    start(page)
    for (const size of [2, 0]) {
      page.resizePosters(size)
      assert.equal(line.at, 11)
      assert.ok(line.ring.isOn)
      assert.equal(line.cards.get(11).style.width, `${cardSize('poster', size).width}px`)
    }
    start(new Page())
  }
})
