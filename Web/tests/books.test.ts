import assert from 'node:assert/strict'
import { test } from 'node:test'
import { strToU8, zipSync } from 'fflate'
import { chaptersOf, fragmentOf, ownCss, resolve, tagsIn, textOf } from '../src/viewers/epub'
import { Unreadable, filesOf, isPdf, openArchive, picturesIn, typeOf, unzip, type Files } from '../src/viewers/files'

const zipped = (files: Record<string, string>) => zipSync(Object.fromEntries(Object.entries(files).map(([name, text]) => [name, strToU8(text)])))
const CONTAINER = '<?xml version="1.0"?><container><rootfiles><rootfile full-path="OEBPS/book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>'
const book = (manifest: string, spine: string, files: Record<string, string> = {}, container = CONTAINER) => unzip(zipped({
  mimetype: 'application/epub+zip', 'META-INF/container.xml': container, 'OEBPS/book.opf': `<package><manifest>${manifest}</manifest><spine>${spine}</spine></package>`, ...files,
}))
/** Files that only have a name and the text in them. */
const plain = (files: Record<string, string>): Files => filesOf(Object.keys(files), async (name) => strToU8(files[name]))

test('chapters come in the order of the spine', async () => {
  const files = book(
    '<item id="b" href="text/two.xhtml"/><item href="text/one.xhtml" id="a" media-type="application/xhtml+xml"/><item id="css" href="style.css"/>', '<itemref idref="a"/><itemref idref="b" linear="no"/>',
    { 'OEBPS/text/one.xhtml': '1', 'OEBPS/text/two.xhtml': '2' },
  )
  assert.deepEqual(await chaptersOf(files), ['OEBPS/text/one.xhtml', 'OEBPS/text/two.xhtml'])
})
test('chapters are found under namespaces, entities, escapes and another case', async () => {
  const files = book(
    "<opf:item id='a' href='Chapter%201.xhtml'/><!-- <item id='c' href='old.xhtml'/> --><opf:item id='b' href='salt&amp;sea.xhtml'></opf:item><opf:item id='d' href='LAST.xhtml'/>",
    "<opf:itemref idref='a'/><opf:itemref idref='b'/><opf:itemref idref='c'/><opf:itemref idref='d'/>",
    { 'OEBPS/Chapter 1.xhtml': '1', 'OEBPS/salt&sea.xhtml': '2', 'OEBPS/last.xhtml': '3', 'OEBPS/old.xhtml': '4' },
  )
  const chapters = await chaptersOf(files)
  assert.deepEqual(chapters, ['OEBPS/Chapter 1.xhtml', 'OEBPS/salt&sea.xhtml', 'OEBPS/LAST.xhtml'])
  assert.equal(textOf(await files.read(chapters[2])), '3')
})
test('chapters that are missing or outside of the book are left out', async () => {
  const files = book('<item id="a" href="here.xhtml"/><item id="b" href="gone.xhtml"/><item id="c" href="https://example.com/far.xhtml"/>', '<itemref idref="b"/><itemref idref="c"/><itemref idref="nobody"/><itemref idref="a"/>', { 'OEBPS/here.xhtml': '1' })
  assert.deepEqual(await chaptersOf(files), ['OEBPS/here.xhtml'])
})
test('what is no EPUB has no chapters', async () => {
  assert.deepEqual(await chaptersOf(unzip(zipped({ '1.jpg': '' }))), [])
  assert.deepEqual(await chaptersOf(unzip(zipped({ 'META-INF/container.xml': '<container/>' }))), [])
  assert.deepEqual(await chaptersOf(unzip(zipped({ 'META-INF/container.xml': CONTAINER }))), [])
})

test('tags have their attributes, whatever quotes they are in', () => {
  assert.deepEqual(tagsIn(`<dc:title>x</dc:title><a b="1 > 0" c = 'it&#39;s &#x201C;' /><![CDATA[<no/>]]>`), [{ name: 'title', attributes: {} }, { name: 'a', attributes: { b: '1 > 0', c: "it's \u201c" } }])
})
test('text is read in the letters it was written in', () => {
  assert.equal(textOf(strToU8('Café')), 'Café')
  assert.equal(textOf(Uint8Array.from([...'<?xml version="1.0" encoding="ISO-8859-1"?>Caf'].map((one) => one.charCodeAt(0)).concat(0xe9))).at(-1), 'é')
  assert.equal(textOf(Uint8Array.from([0xff, 0xfe, 0x41, 0, 0xe9, 0])), 'Aé')
  assert.equal(textOf(strToU8('<meta charset="no-such-thing">é')).at(-1), 'é')
})
test('references are followed from the file they are in', () => {
  assert.equal(resolve('../images/a%20b.png?x#y', 'OEBPS/text/one.xhtml'), 'OEBPS/images/a b.png')
  assert.equal(resolve('/cover.jpg', 'OEBPS/text/one.xhtml'), 'cover.jpg')
  assert.equal(resolve('#note', 'OEBPS/one.xhtml'), 'OEBPS/one.xhtml')
  assert.equal(resolve('../../../../far/up.png', 'OEBPS/one.xhtml'), 'far/up.png')
  for (const away of ['https://example.com/a.png', '//example.com/a.png', 'javascript:alert(1)', 'data:text/html,x', ' HTTP://example.com']) assert.equal(resolve(away, 'one.xhtml'), null, away)
  assert.equal(fragmentOf('two.xhtml#caf%C3%A9'), 'café')
  assert.equal(fragmentOf('two.xhtml'), '')
})

test('a stylesheet points to nothing outside of the book', async () => {
  const files = plain({ 'css/a.css': '', 'css/more.css': 'b { background: url(../img/b.png) } @import "a.css";', 'img/b.png': '', 'fonts/own.woff2': '' }), link = async (file: string) => (files.has(file) ? `blob:${file}` : null)
  const css = await ownCss('@import url("more.css") print; @import "https://example.com/x.css"; /* url(https://example.com/c) */ @font-face { src: url(\'../fonts/own.woff2\') } p { background: url( https://example.com/p.png ) } i { mask: url(#here) } u { background: url(gone.png) }', 'css/a.css', files, link)
  assert.ok(!css.includes('example.com') && !css.includes('@import'), css)
  assert.match(css, /@media print\{b \{ background: url\("blob:img\/b\.png"\) \} \}/)
  assert.match(css, /src: url\("blob:fonts\/own\.woff2"\)/)
  assert.match(css, /mask: url\(#here\)/)
  assert.match(css, /u \{ background: url\("data:,"\) \}/)
})
test('stylesheets that import each other come to an end', async () => {
  const files = plain({ 'a.css': '@import "b.css"; a {}', 'b.css': '@import "a.css"; b {}' })
  assert.ok((await ownCss('@import "b.css";', 'a.css', files, async () => null)).length < 500)
})

test('the pages of a comic are in the order a person would put them in', () => {
  assert.deepEqual(picturesIn(['page10.jpg', 'Page2.PNG', 'page1.webp', 'info.xml', '__MACOSX/._page1.webp', '._page2.png', 'extra/1.jpg', 'Thumbs.db']), ['extra/1.jpg', 'page1.webp', 'Page2.PNG', 'page10.jpg'])
})
test('names in an archive are cleaned up, and folders are no files', async () => {
  const files = filesOf(['.\\Vol 1\\', 'Vol 1\\01.jpg', '/02.jpg', 'Caf\u00c3\u00a9.jpg'], async (name) => strToU8(name))
  assert.deepEqual(files.names, ['Vol 1/01.jpg', '02.jpg', 'Café.jpg'])
  assert.ok(files.has('vol 1/01.JPG') && files.has('Cafe\u0301.jpg') && !files.has('03.jpg'))
  assert.equal(textOf(await files.read('Vol 1/01.jpg')), 'Vol 1\\01.jpg')
  await assert.rejects(files.read('03.jpg'), Unreadable)
})
test('a file is told by what is in it', async () => {
  assert.ok(isPdf(strToU8('\n%PDF-1.7')) && !isPdf(strToU8('PK')))
  const files = await openArchive(zipped({ 'a/1.jpg': 'one', '2.jpg': 'two' }))
  assert.equal(textOf(await files.read('a/1.jpg')), 'one')
  assert.equal(typeOf('a.b/COVER.JPEG'), 'image/jpeg')
  assert.equal(typeOf('script.js'), 'application/octet-stream')
})
test('a damaged file says so', async () => {
  const whole = zipped({ '1.jpg': 'a page '.repeat(500), '2.jpg': 'another page '.repeat(500) })
  assert.throws(() => unzip(whole.slice(0, whole.length - 60)), Unreadable)
  const bad = whole.slice()
  bad.fill(0xff, 36, 60)
  await assert.rejects(unzip(bad).read('1.jpg'), Unreadable)
})
