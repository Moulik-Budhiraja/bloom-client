import { serve } from './setup'
import assert from 'node:assert/strict'
import { afterEach, test } from 'node:test'
import { Client } from '../src/api/client'
import { client } from '../src/state/accounts'
import { disk } from '../src/state/storage'
import { readBook } from '../src/viewers/kept-books'
import { nextSlide } from '../src/viewers/slideshow'
import { youTubeId } from '../src/viewers/trailer'

const owner = new Client('token', 'reader', 'device')
const read = (signal = new AbortController().signal) => readBook('novel', client.peek()!, signal, async (bytes) => {
  const text = new TextDecoder().decode(bytes)
  if (!text.startsWith('page')) throw Error('unreadable')
  return text
})
const full = (text = 'page A') => new Response(text, { headers: { 'Last-Modified': 'Monday', 'Content-Length': String(text.length) } })
const part = (size: number) => new Response('p', { status: 206, headers: { 'Last-Modified': 'Monday', 'Content-Range': 'bytes 0-0/' + size } })
const offline = () => { throw Error('unreachable') }

afterEach(async () => { client.value = null; await disk.forget(owner.accountKey) })

test('a book reopens after only one byte, replaces changed copies, and keeps its last readable copy through outages', async () => {
  client.value = owner
  const first = serve(() => full())
  assert.equal(await read(), 'page A')
  assert.equal(first[0].headers.Range, undefined)
  const next = serve(() => part(6))
  assert.equal(await read(), 'page A')
  assert.equal(next.length, 1)
  assert.equal(next[0].headers.Range, 'bytes=0-0')
  const changed = serve(({ headers }) => headers.Range ? part(7) : full('page AB'))
  assert.equal(await read(), 'page AB')
  assert.equal(changed.length, 2)
  serve(({ headers }) => headers.Range ? part(9) : new Response(null, { status: 503 }))
  assert.equal(await read(), 'page AB')
  serve(() => full('unreadable'))
  await assert.rejects(read(), /unreadable/)
  serve(offline)
  assert.equal(await read(), 'page AB')
  client.value = new Client('second', 'reader', 'device', 'https://elsewhere', 'other-reader')
  await assert.rejects(read(), /reach/)
})

test('access denied, deletion and expiry remove the local copy without silently falling back', async () => {
  client.value = owner
  for (const status of [403, 404, 401]) {
    serve(() => full())
    await read()
    serve(() => new Response(null, { status }))
    await assert.rejects(read(), { status })
    serve(offline)
    await assert.rejects(read(), /reach/)
  }
})

test('a cancelled opening and a late response for another account cannot replace a cached book', async () => {
  client.value = owner
  const stop = new AbortController()
  serve(() => { stop.abort(); return full() })
  await assert.rejects(read(stop.signal), { name: 'AbortError' })
  serve(() => { client.value = null; return full() })
  await assert.rejects(read(), { name: 'AbortError' })
  client.value = owner
  serve(offline)
  await assert.rejects(read(), /reach/)
})

test('the slideshow waits for a photo, retries a miss before skipping it, wraps and stops on cancellation', async () => {
  const stop = new AbortController(), seen: number[] = []
  const at = await nextSlide(1, 3, async (index) => { seen.push(index); return index === 0 }, stop.signal, 0)
  assert.equal(at, 0)
  assert.deepEqual(seen, [2, 2, 0])
  const retry = await nextSlide(2, 3, async () => seen.push(0) === 5, stop.signal, 0)
  assert.equal(retry, 0)
  assert.equal(await nextSlide(0, 2, async () => { stop.abort(); return true }, stop.signal), null)
})

test('trailer links open in place only for recognized YouTube hosts and valid video IDs', () => {
  for (const url of ['youtu.be/abcdefg', 'www.youtube.com/watch?v=abcdefg', 'youtube.com/shorts/abcdefg', 'youtube.com/embed/abcdefg']) assert.equal(youTubeId('https://' + url), 'abcdefg')
  for (const url of ['notyoutube.com/watch?v=abcdefg', 'youtu.be/a', 'youtube.com/videos/abcdefg']) assert.equal(youTubeId('https://' + url), null)
})
