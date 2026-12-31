// A book is a series of pages or an EPUB spine. Only open the current page.
import { unzipSync } from 'fflate'

const format = (path) => {
  const match = /\.(jpe?g|png|webp|gif|avif|bmp)$/i.exec(path)
  return match && match[1].toLowerCase().replace(/^jpg$/, 'jpeg')
}
const clean = (name) => name.replace(/\\/g, '/').replace(/^(\.?\/)+/, '').normalize('NFC')
const order = new Intl.Collator(undefined, { numeric: true, sensitivity: 'base' })

// Zip, by far the most common, works even on TVs without WebAssembly.
function zip(bytes) {
  const names = []
  unzipSync(bytes, { filter: (x) => { if (x.originalSize && x.originalSize < 64000000) names.push(x.name); return false } })
  return { names, read: (path) => unzipSync(bytes, { filter: (x) => x.name === path && x.originalSize < 64000000 })[path], close() {} }
}

/** A reference can point only to another file in this book. */
export function resolve(reference, from) {
  if (!reference || /^(?:[a-z][a-z\d+.-]*:|\/\/)/i.test(reference.trim())) return null
  const parts = reference.startsWith('/') ? [] : from.split('/').slice(0, -1)
  let name = reference.trim().split(/[?#]/)[0]
  try { name = decodeURIComponent(name) } catch (e) { /* A literal percent sign. */ }
  for (const part of name.split('/')) {
    if (part === '..') parts.pop()
    else if (part && part !== '.') parts.push(part)
  }
  return parts.join('/')
}

function decode(bytes) {
  const encoding = bytes[0] === 255 && bytes[1] === 254 ? 'utf-16le' : bytes[0] === 254 && bytes[1] === 255 ? 'utf-16be' : 'utf-8'
  return new TextDecoder(encoding).decode(bytes)
}

function tags(xml, wanted) {
  const result = [], pattern = /<(?:[\w.-]+:)?([\w.-]+)((?:\s+[\w.:-]+\s*=\s*(?:"[^"]*"|'[^']*'))*)\s*\/?>/g
  let match
  while ((match = pattern.exec(xml))) {
    if (match[1] !== wanted) continue
    const attributes = Object.create(null)
    match[2].replace(/([\w.:-]+)\s*=\s*("([^"]*)"|'([^']*)')/g, (_, name, quoted, a, b) => { attributes[name] = (a || b || '').replace(/&amp;/g, '&') })
    result.push(attributes)
  }
  return result
}

async function spine(find, read) {
  const container = find('META-INF/container.xml')
  if (!container) return []
  const root = tags(decode(await read(container)), 'rootfile')[0]
  const book = root && find(root['full-path'])
  if (!book) return []
  const xml = decode(await read(book)).replace(/<!--[\s\S]*?-->/g, ''), paths = new Map()
  for (const { id, href } of tags(xml, 'item')) paths.set(id, find(resolve(href, clean(book))))
  return tags(xml, 'itemref').map(({ idref }) => paths.get(idref)).filter(Boolean)
}

/** Parse inertly. Build fresh elements for the words, never copy book markup, styles, scripts or external links into the TV app. */
async function chapter(path, find, read) {
  const source = document.createElement('template'), page = document.createElement('article'), pictures = [], urls = []
  source.innerHTML = decode(await read(path))
  const copy = (from, to) => {
    for (const node of Array.from(from.childNodes)) {
      if (node.nodeType === 3) { to.appendChild(document.createTextNode(node.nodeValue)); continue }
      const name = node.localName
      if (!name || /^(head|script|style|title|noscript|iframe|object|template)$/i.test(name)) continue
      if (name === 'img' || name === 'image') {
        const file = find(resolve(node.getAttribute('src') || node.getAttribute('href') || node.getAttribute('xlink:href'), clean(path)))
        if (file && format(file)) pictures.push([file, to.appendChild(document.createElement('img'))])
        continue
      }
      const tag = /^(h[1-6]|p|b|strong|i|em|br|blockquote|div|li|pre|sup|sub|hr)$/.test(name) ? name : ''
      const el = tag ? to.appendChild(document.createElement(tag)) : to
      if (/^(p|blockquote|h\d)$/.test(tag)) el.style.marginBottom = '0.65em'
      if (tag === 'pre') el.style.whiteSpace = 'pre-wrap'
      copy(node, el)
    }
  }
  copy(source.content, page)
  page.release = () => urls.forEach((url) => URL.revokeObjectURL(url))
  for (const [file, image] of pictures) {
    try {
      const url = URL.createObjectURL(new Blob([await read(file)], { type: 'image/' + format(file) }))
      urls.push(url)
      Object.assign(image.style, { display: 'block', margin: 'auto', maxWidth: '100%', maxHeight: '880px' })
      image.src = url
    } catch (e) { image.remove() }
  }
  return page
}

/** The large readers come from the app package only when called for. */
function reader(name) {
  if (window[name]) return Promise.resolve(window[name])
  return new Promise((resolve, reject) => {
    const script = document.createElement('script')
    script.onload = () => { script.remove(); resolve(window[name]) }
    script.onerror = () => { script.remove(); reject(new Error()) }
    script.src = name + '.js'
    document.head.appendChild(script)
  })
}

export async function openBook(bytes) {
  if (decode(bytes.subarray(0, 1024)).includes('%PDF-')) return (await reader('viewerPDF'))(bytes)
  const files = bytes[0] === 80 && bytes[1] === 75 ? zip(bytes) : await (await reader('viewerArchive'))(bytes)
  try {
    const map = new Map(files.names.map((name) => [clean(name).toLowerCase(), name]))
    const find = (name) => name && map.get(clean(name).toLowerCase())
    const chapters = await spine(find, files.read)
    if (chapters.length) return { count: chapters.length, chapters: true, page: (index) => chapter(chapters[index], find, files.read), close: files.close }
    const pages = files.names.filter((name) => format(name) && !/(^|\/)(__MACOSX\/|\._)/.test(clean(name))).sort(order.compare)
    if (!pages.length) throw new Error()
    return {
      count: pages.length, close: files.close,
      async page(index) {
        const path = pages[index]
        return new Blob([await files.read(path)], { type: 'image/' + format(path) })
      },
    }
  } catch (error) { files.close(); throw error }
}
