import './setup.mjs'
import 'fake-indexeddb/auto'
import test from 'node:test'
import assert from 'node:assert/strict'
import { Download, entries, discard, savePosition, savedFile } from '../src/offlineStore.js'
import { downloadAction, openOffline, resumeDownloads, stopDownloads } from '../src/offline.js'
import { app, close, start, top } from '../src/app.js'
import { Page } from '../src/ui.js'

const film = {
  Id: 'film', Type: 'Movie', Name: 'Arrival', RunTimeTicks: 1280e7, Path: '/where/the/file/is',
  UserData: { PlaybackPositionTicks: 400e7 }, CanDownload: true,
  MediaSources: [{ Id: 'film', Size: 8, ETag: 'revision-1', Container: 'mp4', DirectStreamUrl: '/stream?api_key=secret',
    MediaStreams: [{ Type: 'Video', Codec: 'h264', Width: 1280, DeliveryUrl: '/stream?api_key=secret' }] }],
}
const client = {
  item: async () => film, me: async () => ({ Policy: { EnableContentDownloading: true } }),
  url: (path) => 'https://server' + path, authorization: 'MediaBrowser Token="secret"',
}
const until = async (ok) => {
  for (let n = 0; n < 100; n++) {
    if (await ok()) return
    await new Promise((done) => setTimeout(done, 5))
  }
  assert.fail('Timed out waiting for the download')
}
const original = document.createElement
function decoder(t, accepts = true) {
  t.mock.method(document, 'createElement', (tag) => {
    const el = original(tag)
    if (tag === 'video') {
      el.canPlayType = (type) => type === 'video/mp4' ? 'maybe' : ''
      el.videoWidth = accepts ? 1280 : 0
      el.load = () => { if (el.onloadeddata) el.onloadeddata() }
    }
    return el
  })
}

test('a download opens after a cold start, observes account boundaries and contains no addresses or credentials', async (t) => {
  decoder(t)
  t.mock.method(globalThis, 'fetch', async (url, options) => {
    assert.equal(url, 'https://server/Items/film/Download')
    assert.equal(options.headers.Authorization, client.authorization)
    return new Response('abcdefgh')
  })
  const owner = 'mine', download = new Download(owner, client, film)
  const progress = []
  await download.save(null, (x) => progress.push(x.received))
  assert.deepEqual(progress, [0, 8, 8])
  const [saved] = await entries(owner)
  assert.equal(saved.complete, true)
  assert.equal(saved.position, 400)
  assert.doesNotMatch(JSON.stringify(saved), /secret|stream\?|where\/the\/file/)
  assert.deepEqual(await entries('elsewhere'), [])
  const blob = await savedFile(saved)
  assert.equal(await blob.text(), 'abcdefgh')
  assert.equal(blob.type, 'video/mp4')
  await savePosition(saved, 502)
  assert.equal((await entries(owner))[0].position, 502)
  await discard(saved)
  await savePosition(saved, 583)
  assert.deepEqual(await entries(owner), [])
  await assert.rejects(savedFile(saved), /missing/)
})

test('the download endpoint is never contacted without permission, enough storage or a supported container', async (t) => {
  decoder(t)
  const calls = t.mock.method(globalThis, 'fetch', async () => { throw Error('Unexpected download') })
  const save = (options) => new Download('denied', { ...client, ...options }, film).save(null, () => {})
  await assert.rejects(save({ me: async () => ({ Policy: { EnableContentDownloading: false } }) }), /can’t download/)
  await assert.rejects(save({ item: async () => ({ ...film, CanDownload: false }) }), /can’t download/)
  await assert.rejects(save({ item: async () => ({ ...film, MediaSources: [{ Container: 'avi' }] }) }), /offline/)
  Object.defineProperty(navigator, 'storage', { configurable: true, value: { estimate: async () => ({ quota: 9, usage: 4 }) } })
  t.after(() => { delete navigator.storage })
  await assert.rejects(save({}), /space/)
  assert.equal(calls.mock.calls.length, 0)
  assert.equal(downloadAction({ ...film, Type: 'Series' }), null)
  assert.equal(downloadAction({ ...film, CanDownload: false }), null)
  assert.equal(downloadAction({ ...film, LocationType: 'Virtual' }), null)
})

test('a server rejection and a decoder failure leave no entry marked as saved', async (t) => {
  decoder(t, false)
  let permission = false
  t.mock.method(globalThis, 'fetch', async () => permission ? new Response('abcdefgh') : new Response(null, { status: 403 }))
  const save = () => new Download('failed', client, film).save(null, () => {})
  await assert.rejects(save(), /can’t download/)
  permission = true
  await assert.rejects(save(), /can’t play/)
  assert.deepEqual(await entries('failed'), [])
})

test('interruption keeps only confirmed bytes, a bad range or different revision never gets appended, and resuming joins the parts', async (t) => {
  decoder(t)
  const owner = 'partial', calls = [], replies = [
    new Response('abcd'),
    new Response('bcde', { status: 206, headers: { 'Content-Range': 'bytes 1-4/8' } }),
    new Response('efgh', { status: 206, headers: { 'Content-Range': 'bytes 4-7/8' } }),
  ]
  t.mock.method(globalThis, 'fetch', async (url, { headers }) => { calls.push(headers.Range); return replies.shift() })
  const save = (previous, server = client) => new Download(owner, server, film).save(previous, () => {})
  await assert.rejects(save(null), /interrupted/)
  const [partial] = await entries(owner)
  assert.equal(partial.received, 4)
  assert.ok(!partial.complete)
  await assert.rejects(save(partial, { ...client, item: async () => ({ ...film, MediaSources: [{ ...film.MediaSources[0], ETag: 'replacement' }] }) }), /changed/)
  await assert.rejects(save(partial), /changed/)
  const result = await save(partial)
  assert.deepEqual(calls, [undefined, 'bytes=4-', 'bytes=4-'])
  assert.equal(await (await savedFile(result)).text(), 'abcdefgh')
})

test('when the server ignores the Range header a fresh transfer replaces the old bytes', async (t) => {
  decoder(t)
  let next = 'bad'
  t.mock.method(globalThis, 'fetch', async () => new Response(next))
  const save = (previous) => new Download('fresh', client, film).save(previous, () => {})
  await assert.rejects(save(null), /interrupted/)
  next = 'abcdefgh'
  const result = await save((await entries('fresh'))[0])
  assert.equal(await (await savedFile(result)).text(), next)
})

test('downloads can be managed from the remote without connecting to the server again', async (t) => {
  decoder(t)
  app.account = { server: 'tv', user: 'one' }
  app.client = client
  const requests = t.mock.method(globalThis, 'fetch', async () => new Response('abcdefgh'))
  start(new Page())
  downloadAction(film)[1]()
  const page = top()
  await until(() => page.line && page.line.list.length === 3)
  close()
  app.account = { server: 'tv2', user: 'one' }
  const other = openOffline()
  await until(() => other.line)
  assert.equal(other.status.textContent || other.status.words, 'No downloads yet')
  close()
  app.account = { server: 'tv', user: 'one' }
  const again = openOffline()
  await until(() => again.line)
  assert.equal(again.line.id, film.Id)
  again.key('right')
  again.key('right')
  again.key('ok')
  assert.notEqual(top(), again)
  top().key('down')
  top().key('ok')
  await until(() => again.line && !again.line.id)
  assert.equal(requests.mock.calls.length, 1)
  close()
})

test('switching accounts stops the active transfer without exposing a partial file', async (t) => {
  decoder(t)
  app.account = { server: 'one', user: 'two' }
  app.client = client
  let aborted = false
  t.mock.method(globalThis, 'fetch', async (url, { signal }) => new Promise((resolve, reject) => {
    signal.addEventListener('abort', () => { aborted = true; reject(Error('Cancelled')) })
  }))
  start(new Page())
  const page = openOffline(film)
  await until(() => page.line)
  stopDownloads()
  assert.ok(aborted)
  assert.deepEqual(await entries(JSON.stringify(['one', 'two'])), [])
  close()
})

test('a network interruption resumes, a deliberate pause survives both reconnect and relaunch', async (t) => {
  decoder(t)
  app.client = client
  app.account = { server: 'tv', user: 'restart' }
  const owner = JSON.stringify(['tv', 'restart'])
  let stage = 0
  t.mock.method(globalThis, 'fetch', async (url, { signal }) => {
    stage++
    if (stage === 1) return new Response('abcd')
    if (stage === 2) return new Promise((resolve, reject) => signal.addEventListener('abort', () => reject(Error('Paused'))))
    return new Response('efgh', { status: 206, headers: { 'Content-Range': 'bytes 4-7/8' } })
  })
  await assert.rejects(new Download(owner, client, film).save(null, () => {}), /interrupted/)
  start(new Page())
  await resumeDownloads()
  const page = openOffline()
  await until(() => page.line && stage === 2)
  page.key('ok')
  await until(async () => (await entries(owner))[0].paused)
  close()
  stopDownloads()
  await resumeDownloads()
  const again = openOffline()
  await until(() => again.line)
  assert.equal(stage, 2)
  again.key('ok')
  await until(async () => (await entries(owner))[0].complete)
  const [entry] = await entries(owner)
  assert.equal(entry.paused, false)
  assert.equal(await (await savedFile(entry)).text(), 'abcdefgh')
  close()
})

test('a saved book uses the original download and has no media decoder requirement', async (t) => {
  const book = { Type: 'Book', Id: 'story', Name: 'Story', Path: '/Books/story.epub', UserData: { PlayedPercentage: 70 } }
  t.mock.method(globalThis, 'fetch', async () => new Response('original'))
  const result = await new Download('books', { ...client, item: async () => book }, book).save(null, () => {})
  assert.equal(result.item.UserData.PlayedPercentage, 70)
  assert.equal(result.item.Path, undefined)
  assert.equal(await (await savedFile(result)).text(), 'original')
})
