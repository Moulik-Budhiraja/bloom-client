import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import './setup.mjs'
const { addresses, isAtLeast } = await import('../src/api.js')
const text = await import('../src/text.js')
const { withoutVersions } = await import('../src/pages.js')
const { credits } = await import('../src/title.js')

test('the welcome screen uses the default text scale before an account loads', () => {
  const css = readFileSync(new URL('../app/style.css', import.meta.url), 'utf8').replace(/\/\*[^]*?\*\//g, '')
  const root = [...css.matchAll(/([^{}]+)\{([^{}]*)\}/g)]
    .filter(([, selectors]) => selectors.split(',').some(s => ['html', ':root'].includes(s.trim())))
    .flatMap(([, , declarations]) => declarations.split(';').map(d => d.trim()))
  // A font shorthand on html also resets the size used by every rem on the page.
  assert.deepEqual(root.filter(d => /^font(?:-size)?\s*:/.test(d)), ['font-size:10px'])
})

test('an address can be typed in many ways', () => {
  assert.deepEqual(addresses('192.168.1.20'), ['http://192.168.1.20:8096', 'https://192.168.1.20', 'http://192.168.1.20'])
  assert.deepEqual(addresses(' https://films.example.com/web/index.html '), ['https://films.example.com', 'https://films.example.com:8096'])
  assert.deepEqual(addresses('http://nas:8096/'), ['http://nas:8096'])
  assert.deepEqual(addresses(''), [])
})
test('versions are compared by number', () => {
  assert.equal(isAtLeast('10.10.1', '10.9'), true)
  assert.equal(isAtLeast('10.8.10', '10.9'), false)
  assert.equal(isAtLeast('12.4.0', '10.10'), true)
})
test('times and lines read well', () => {
  assert.equal(text.clock(3725), '1:02:05')
  assert.equal(text.left(4500), '1 hr 15 min left')
  assert.equal(text.runtime(7200), '2h')
  assert.equal(text.watchLine({ Type: 'Episode', ParentIndexNumber: 1, IndexNumber: 2, Name: 'Two', RunTimeTicks: 3e10, UserData: { PlaybackPositionTicks: 1.2e10 } }), 'S1 E2 · 30 min left')
  assert.equal(text.track({ Index: 1, Language: 'eng', Title: 'Surround 5.1', Channels: 6 }, true), 'English 5.1')
  assert.equal(text.track({ Index: 1, Language: 'ita', IsForced: true }), 'Italian, forced')
})
test('a title listed once for each of its files is shown once, with its progress', () => {
  const film = (Id, at) => ({ Id, Type: 'Movie', Name: 'Dune', ProductionYear: 2021, UserData: { PlaybackPositionTicks: at } })
  assert.deepEqual(withoutVersions([film('a', 0), film('b', 5)]).map((x) => x.Id), ['b'])
})
test('directors come after the cast', () => {
  const people = credits([{ Id: '1', Name: 'Denis', Type: 'Director' }, { Id: '2', Name: 'Zendaya', Type: 'Actor', Role: 'Chani' }, { Id: '1', Name: 'Denis', Type: 'Writer' }])
  assert.deepEqual(people.map((x) => [x.Name, x.roles.join()]), [['Zendaya', 'Chani'], ['Denis', 'Writer,Director']])
})

test('a season and an episode go by the name of their show', () => {
  const season = { Type: 'Season', Name: 'Season 1', SeriesName: 'Agent Carter', UserData: { UnplayedItemCount: 8 } }
  assert.equal(text.name(season), 'Agent Carter')
  assert.equal(text.line(season, true), 'Season 1 \u00b7 8 unwatched')
  assert.equal(text.line(season), 'Season 1')
  assert.equal(text.name({ Type: 'Episode', Name: 'Valediction', SeriesName: 'Agent Carter' }), 'Agent Carter')
  assert.equal(text.name({ Type: 'Season', Name: 'Season 1' }), 'Season 1')
  assert.equal(text.name({ Type: 'Movie', Name: 'Alien' }), 'Alien')
})
