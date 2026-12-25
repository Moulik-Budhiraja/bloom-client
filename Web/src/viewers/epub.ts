// Reads what an EPUB says about itself: which files are its chapters, and how they point to each other. It's text only, so that it runs anywhere.
import type { Files } from './files'

export interface Tag { name: string; attributes: Record<string, string> }
const NAMED: Record<string, string> = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'" }
const unescaped = (text: string) => text.replace(/&(?:#x([\da-f]+)|#(\d+)|(\w+));/gi, (whole, hex, number, name) => (name ? NAMED[name] ?? whole : String.fromCodePoint(Math.min(0x10ffff, hex ? parseInt(hex, 16) : Number(number)))))
/** The tags of an XML file in order, without their namespaces. */
export function tagsIn(xml: string): Tag[] {
  const plain = xml.replace(/<!--[\s\S]*?-->|<!\[CDATA\[[\s\S]*?\]\]>/g, '')
  return [...plain.matchAll(/<([\w.-]+:)?([\w.-]+)((?:\s+[\w.:-]+\s*=\s*(?:"[^"]*"|'[^']*'))*)\s*\/?>/g)].map(([, , name, attributes]) => ({
    name, attributes: Object.fromEntries([...attributes.matchAll(/([\w.:-]+)\s*=\s*(?:"([^"]*)"|'([^']*)')/g)].map(([, key, double, single]) => [key, unescaped(double ?? single)])),
  }))
}

/** Text in whatever letters the file says it's in. */
export function textOf(bytes: Uint8Array): string {
  const marked = bytes[0] === 0xff && bytes[1] === 0xfe ? 'utf-16le' : bytes[0] === 0xfe && bytes[1] === 0xff ? 'utf-16be' : null
  const said = marked ?? /(?:encoding|charset)\s*=\s*["']?([\w-]+)/i.exec(new TextDecoder('latin1').decode(bytes.subarray(0, 1024)))?.[1]
  try { return new TextDecoder(said ?? 'utf-8').decode(bytes) } catch { return new TextDecoder().decode(bytes) }
}

const decoded = (text: string) => { try { return decodeURIComponent(text) } catch { return text } }
export const fragmentOf = (reference: string) => decoded(/#(.*)$/s.exec(reference)?.[1] ?? '')
/** The file that another one means by a reference, or nothing when it's outside of the book. */
export function resolve(reference: string, from: string): string | null {
  const plain = reference.trim().replace(/[?#].*$/s, '')
  if (/^([a-z][a-z\d+.-]*:|\/\/)/i.test(plain)) return null
  if (!plain) return from
  const parts = plain.startsWith('/') ? [] : from.split('/').slice(0, -1)
  for (const part of decoded(plain).split('/')) if (part === '..') parts.pop(); else if (part && part !== '.') parts.push(part)
  return parts.join('/')
}

/** The files of an EPUB in reading order, or none when it isn't one. */
export async function chaptersOf(files: Files): Promise<string[]> {
  const container = 'META-INF/container.xml'
  if (!files.has(container)) return []
  const book = tagsIn(textOf(await files.read(container))).find((tag) => tag.name === 'rootfile')?.attributes['full-path']
  if (!book || !files.has(book)) return []
  const tags = tagsIn(textOf(await files.read(book))), items = new Map(tags.filter((tag) => tag.name === 'item').map(({ attributes: { id, href } }) => [id, href]))
  return tags.filter((tag) => tag.name === 'itemref').flatMap((tag) => {
    const href = items.get(tag.attributes.idref), file = href ? resolve(href, book) : null
    return file && files.has(file) ? [file] : []
  })
}

const ADDRESS = `url\\(\\s*(?:"([^"]*)"|'([^']*)'|([^)"']*?))\\s*\\)`
const IN_CSS = new RegExp(`/\\*[\\s\\S]*?\\*/|@import\\s+(?:${ADDRESS}|"([^"]*)"|'([^']*)')([^;]*);?|${ADDRESS}`, 'gi')
/** A stylesheet that asks for nothing by itself: sheets it imports are put in, and what it points to is given by `link`. */
export async function ownCss(css: string, from: string, files: Files, link: (file: string) => Promise<string | null>, depth = 0): Promise<string> {
  const parts: (string | Promise<string>)[] = []
  let end = 0
  for (const match of css.matchAll(IN_CSS)) {
    parts.push(css.slice(end, match.index))
    end = match.index + match[0].length
    const [whole, a, b, c, d, e, when, f, g, h] = match, reference = a ?? b ?? c ?? d ?? e ?? f ?? g ?? h ?? '', file = resolve(reference, from)
    if (whole.startsWith('/*')) continue
    if (/^@import/i.test(whole)) {
      if (!file || !files.has(file) || depth > 4) continue
      const media = when?.trim() && !/^(layer|supports)/i.test(when.trim()) ? when.trim() : ''
      parts.push(files.read(file).then((bytes) => ownCss(textOf(bytes), file, files, link, depth + 1), () => '').then((sheet) => (media ? `@media ${media}{${sheet}}` : sheet)))
    } else if (/^(#|data:)/i.test(reference.trim())) parts.push(whole)
    else parts.push((file && file !== from ? link(file) : Promise.resolve(null)).then((url) => `url("${url ?? 'data:,'}")`))
  }
  return (await Promise.all([...parts, css.slice(end)])).join('')
}
