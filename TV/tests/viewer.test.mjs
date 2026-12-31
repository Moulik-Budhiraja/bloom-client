import test from 'node:test'
import assert from 'node:assert/strict'
import { strToU8, zipSync } from 'fflate'
import { wait } from './setup.mjs'
const { app, close, start, top } = await import('../src/app.js')
const { Page, Menu } = await import('../src/ui.js')
const { view } = await import('../src/viewer.js')
const { openBook, resolve } = await import('../src/viewerBooks.js')

const book = { Type: 'Book', Name: 'Book', Id: 'book' }
const photo = (Id) => ({ Type: 'Photo', Name: 'Photo ' + Id, Id })
const library = (items = [], extra = {}) => {
  app.account = { user: 'reader', server: 'server' }
  app.client = Object.assign({ forget() {}, item: async (id) => photo(id), image: (id) => 'photo/' + id }, extra)
  const home = new Page()
  home.grid = home.add({ items, count: items.length, el: document.createElement('div'), isReady: true, focus() {} })
  start(home)
  return home
}
const comic = () => zipSync({ '10.png': strToU8('three'), '2.jpg': strToU8('two'), '1.jpg': strToU8('one'), '._index.jpg': strToU8('hidden'), '__MACOSX/test.png': strToU8('hidden') })

test('album navigation begins on the selected photo, skips videos, and stops at both ends', async () => {
  const items = [photo('first'), { Type: 'Video' }, photo('second')]
  const home = library(items)
  const page = view(items[2])
  assert.equal(page.index, 1)
  assert.equal(page.loading.src, 'photo/second')
  const oldImage = page.loading.onload
  page.key('right')
  assert.equal(page.index, 1)
  page.key('left')
  page.key('left')
  assert.equal(page.index, 0)
  oldImage()
  assert.equal(page.picture, null)
  page.loading.onload()
  assert.equal(page.picture.src, 'photo/first')
  page.key('ok')
  assert.ok(top() instanceof Menu)
  top().key('ok')
  assert.equal(page.playing, true)
  assert.ok(page.timer)
  page.plays('pause')
  assert.equal(page.playing, false)
  page.key('ok')
  top().key('down')
  top().key('ok')
  assert.equal(page.zoom, 2)
  page.picture.offsetWidth = 1920
  page.key('left')
  assert.ok(page.x > 0)
  assert.equal(page.back(), true)
  assert.equal(page.zoom, 0)
  assert.equal(page.back(), false)
  close()
  assert.equal(top(), home)
})

test('a partially loaded album can turn into the next page without losing sort or selection', async () => {
  const photos = [photo('d'), photo('c'), photo('b'), photo('a')]
  const home = library([photos[1]], { async items(query) {
    assert.equal(query.parentId, 'album')
    assert.equal(query.sortOrder, 'Descending')
    assert.equal(query.includeItemTypes, 'Photo')
    return { Items: photos.slice(query.startIndex, query.startIndex + 2), TotalRecordCount: photos.length }
  } })
  home.query = { parentId: 'album', sortOrder: 'Descending' }
  home.grid.count = photos.length
  const page = view(photos[1])
  await wait(10)
  assert.equal(page.count, 4)
  assert.equal(page.index, 1)
  page.key('right')
  assert.equal(page.item.Id, 'b')
  close()
})

test('favorite acts on the current photo, and a rejected change can be retried', async () => {
  let tries = 0
  const items = [photo('a'), photo('b')]
  library(items, { async setFavorite(id, on) {
    assert.equal(id, 'b')
    assert.equal(on, true)
    if (++tries === 1) throw new Error()
  } })
  const page = view(items[0])
  page.key('right')
  page.loading.onload()
  page.key('ok')
  for (let i = 0; i < 3; i++) top().key('down')
  top().key('ok')
  await wait(5)
  assert.ok(top() instanceof Menu)
  top().key('ok')
  await wait(5)
  assert.equal(tries, 2)
  assert.equal(page.item.UserData.IsFavorite, true)
  assert.equal(items[0].UserData, undefined)
  close()
})

test('comic pages follow printed numbering and ignore Mac metadata', async () => {
  const file = await openBook(comic())
  assert.equal(file.count, 3)
  assert.equal(await (await file.page(1)).text(), 'two')
  assert.equal((await file.page(2)).type, 'image/png')
  file.close()
  await assert.rejects(openBook(zipSync({ 'README.txt': strToU8('No pages') })))
})

test('EPUB reads its spine, not image order, and resolves only references within the book', async () => {
  const file = await openBook(zipSync({
    'META-INF/container.xml': strToU8('<container><rootfile full-path="Text/main.opf" /></container>'),
    'Text/main.opf': strToU8('<opf:manifest><opf:item id="one" href="../one.xhtml"/><opf:item id="two" href="chapter%202.xhtml"/><item id="lost" href="http://outside/x"/></opf:manifest><spine><itemref idref="one"/><itemref idref="two"/><itemref idref="lost"/></spine>'),
    'one.xhtml': strToU8('<p>First</p>'),
    'Text/chapter 2.xhtml': strToU8('<p>Second</p>'),
    'cover.jpg': strToU8('cover'),
  }))
  assert.equal(file.chapters, true)
  assert.equal(file.count, 2)
  assert.equal(resolve('../images/cover%20art.jpg#abc', 'book/one.xhtml'), 'images/cover art.jpg')
  for (const ref of ['https://server/x', '//server/x', 'data:image/jpeg;base64,abc', 'javascript:example']) assert.equal(resolve(ref, 'one.xhtml'), null)
  file.close()
})

test('only a displayed comic page is saved, another server has its own place, and the last page marks it read', async () => {
  const marks = []
  library([], { answer: async (path) => {
    assert.equal(path, '/Items/book/Download')
    return new Response(comic())
  }, async setPlayed(id, on) { marks.push([id, on]) } })
  let page = view(book)
  await wait(10)
  assert.equal(page.count, 3)
  page.loading.onload()
  page.key('right')
  await wait(5)
  page.loading.onload()
  page.key('right')
  await wait(5)
  close()
  assert.deepEqual(marks, [])
  page = view(book)
  await wait(10)
  assert.equal(page.index, 1)
  page.key('right')
  await wait(5)
  page.loading.onload()
  await wait(5)
  assert.deepEqual(marks, [['book', true]])
  close()
  app.account.server = 'elsewhere'
  page = view(book)
  await wait(10)
  assert.equal(page.index, 0)
  close()
})

test('a refused book explains permissions and a late download never reopens a closed reader', async () => {
  let again
  library([], { async answer() { throw Object.assign(new Error(), { status: 403 }) } })
  const page = view(book)
  await wait(5)
  assert.match(page.notice.words, /account/)
  app.client.answer = () => new Promise((resolve) => { again = resolve })
  page.key('ok')
  close()
  again(new Response(comic()))
  await wait(5)
  assert.equal(page.book, null)
})

test('offline books turn pages and remember where to resume without asking the server', async () => {
  const calls = []
  library([], { answer: () => calls.push('download'), setPlayed: () => calls.push('mark') })
  const offline = new Blob([comic()]), item = { Type: 'Book', Name: 'Saved', Id: 'saved' }
  const page = view(item, { offline })
  await wait(10)
  page.key('right')
  page.key('right')
  await wait(5)
  page.loading.onload()
  close()
  const next = view(item, { offline })
  await wait(10)
  assert.equal(next.index, 2)
  assert.deepEqual(calls, [])
  close()
})

test('OK from an album opens its photos in order, and Read from book details opens the reader', async () => {
  const { show } = await import('../src/pages.js')
  const { useClient } = await import('../src/art.js')
  const title = { ...book, Id: 'on-shelf' }
  const items = [photo('a'), photo('b')]
  library([], {
    items: async (query) => ({ Items: query.parentId === 'album' ? items : [], TotalRecordCount: query.parentId === 'album' ? items.length : 0 }),
    item: async (id) => id === title.Id ? title : photo(id),
    similar: async () => [], extras: async () => [], theme: async () => null,
    answer: async () => new Response(comic()),
  })
  useClient(app.client)
  const album = show({ Id: 'album', Name: 'Album', Type: 'PhotoAlbum' })
  await wait(10)
  assert.equal(album.grid.shape, 'square')
  album.key('right')
  album.key('ok')
  assert.equal(top().item.Id, 'b')
  top().key('left')
  assert.equal(top().item.Id, 'a')
  close()
  assert.equal(top(), album)
  close()
  const details = show(title)
  await wait(10)
  assert.equal(details.actions.list[0].el.firstChild.words, 'Read')
  details.key('ok')
  await wait(10)
  assert.equal(top().count, 3)
  close()
  assert.equal(top(), details)
  close()
})
