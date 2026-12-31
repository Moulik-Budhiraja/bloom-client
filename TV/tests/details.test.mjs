import test from 'node:test'
import assert from 'node:assert/strict'
import { wait } from './setup.mjs'
const { app, close, start, top, useAccount } = await import('../src/app.js')
const { metadata, showDetails, webAddress } = await import('../src/details.js')
const { Page } = await import('../src/ui.js')
const { show } = await import('../src/pages.js')
const account = { base: 'http://server', user: 'me', token: 't', version: '12.1.0' }
const film = { Id: 'a', Name: 'A film', Type: 'Movie' }

test('each version keeps its own file and tracks, and links are restricted to public web schemes', () => {
  const rows = metadata({ ...film, ExternalUrls: [{ Url: 'file:///one' }, { Url: 'https://example.org/1', Name: 'Web' }],
    MediaSources: [
      { Name: 'Theatrical', Path: '/a', Container: 'mkv', MediaStreams: [
        { Type: 'Video', Codec: 'hevc', Width: 3840, Height: 2160, VideoRangeType: 'HDR10' },
        { Type: 'Audio', Codec: 'ac3', Language: 'eng' }, { Type: 'Subtitle', Codec: 'srt' },
      ] },
      { Name: 'Extended', Path: '/b', MediaStreams: [{ Type: 'Video', Codec: 'h264' }] },
    ] })
  const values = (label) => rows.filter((r) => r.label === label).map((r) => r.value)
  assert.deepEqual(values('Location'), ['/a', '/b'])
  assert.match(values('')[0], /Theatrical.*4K/)
  assert.match(values('')[1], /Extended/)
  assert.deepEqual(values('Video'), ['3840 × 2160 · HEVC · HDR10', 'H264'])
  assert.match(values('Audio')[0], /Dolby Digital/)
  assert.match(values('Subtitles')[0], /SRT/)
  assert.deepEqual(rows.at(-1).choices.map((x) => x.name), ['Web'])
  for (const unsafe of ['javascript:alert(1)', 'https://name:password@example.org/', 'data:,test', 'https://example.org/' + 'a'.repeat(2000)]) assert.equal(webAddress(unsafe), null)
  assert.deepEqual(metadata(film), [])
})

test('long descriptions and file lists scroll in both directions even without a visible button', () => {
  start(new Page())
  const details = showDetails(film)
  details.scroll.offsetHeight = 2680
  details.line.el.offsetTop = 2500
  details.line.blur()
  details.at = -1
  details.key('down')
  assert.equal(details.y, 800)
  details.key('down')
  assert.equal(details.y, 1600)
  assert.ok(details.line)
  details.key('up')
  details.key('up')
  assert.equal(details.y, 0)
  close()
})

test('a slow title opens Details immediately, shares the answer, and cannot reopen after Back', async () => {
  useAccount(account)
  start(new Page())
  let asked = 0, finish
  const waiting = new Promise((resolve) => { finish = resolve })
  globalThis.fetch = async (url) => {
    const path = new URL(url).pathname
    if (path === '/Items/a') { asked++; await waiting }
    return { ok: true, text: async () => JSON.stringify(path === '/Items/a' ? { ...film, GenreItems: [{ Id: 'g', Name: 'Comedy' }] } : { Items: [] }) }
  }
  const title = show(film)
  title.details()
  assert.notEqual(top(), title)
  close()
  title.details()
  const details = top()
  assert.equal(details.lines.length, 1)
  finish()
  await wait(50)
  assert.equal(asked, 1)
  assert.equal(details.lines.length, 2)
  assert.equal(app.pages.length, 3)
  details.key('ok')
  assert.equal(top().query.genreIds, 'g')
  close()
  close()
  assert.equal(top(), title)
  start(new Page())
  useAccount(null)
})

test('unavailable episodes have details and cannot accidentally mark or play on the first press', () => {
  useAccount(account)
  const title = show({ Id: 'lost', Name: 'Missing', Type: 'Episode', LocationType: 'Virtual' })
  assert.equal(title.actions.list[0].key, 'Details')
  assert.equal(title.actions.list.some((x) => x.key === 'play'), false)
  title.actions.play()
  assert.equal(app.player, null)
  start(new Page())
  useAccount(null)
})
