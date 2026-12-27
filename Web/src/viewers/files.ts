// Takes book files apart: EPUBs and comics are archives, and each of their files is only unpacked when it's needed.
import { unzipSync } from 'fflate'

/** What's in the file isn't a book, or it's damaged. */
export class Unreadable extends Error {}
export interface Files { names: string[]; has: (name: string) => boolean; read: (name: string) => Promise<Uint8Array> }

const startsWith = (bytes: Uint8Array, text: string) => [...text].every((one, i) => bytes[i] === one.charCodeAt(0))
export const isPdf = (bytes: Uint8Array) => new TextDecoder('latin1').decode(bytes.subarray(0, 1024)).includes('%PDF-')

/** Zip files say in what letters a name is written, but many leave that out, and some come with Windows's slashes. */
function cleanName(name: string): string {
  let text = name
  if (/[\x80-\xff]/.test(name) && !/[^\x00-\xff]/.test(name)) try { text = new TextDecoder('utf-8', { fatal: true }).decode(Uint8Array.from(name, (one) => one.charCodeAt(0))) } catch { /* Then it's as it was. */ }
  return text.replaceAll('\\', '/').replace(/^(\.?\/)+/, '')
}
/** Books are made on systems where Cover.JPG and cover.jpg are the same file. */
const fold = (name: string) => name.normalize('NFC').toLowerCase()

export function filesOf(names: string[], read: (name: string) => Promise<Uint8Array>): Files {
  const known = new Map<string, string>(), clean: string[] = []
  for (const name of names) {
    const text = cleanName(name)
    if (text.endsWith('/')) continue
    clean.push(text)
    known.set(text, name)
    if (!known.has(fold(text))) known.set(fold(text), name)
  }
  const find = (name: string) => known.get(name) ?? known.get(fold(name))
  return { names: clean, has: (name) => find(name) !== undefined, read: async (name) => { const found = find(name); if (found === undefined) throw new Unreadable(); return read(found) } }
}

export function unzip(bytes: Uint8Array): Files {
  const names: string[] = []
  try { unzipSync(bytes, { filter: (file) => { names.push(file.name); return false } }) } catch { throw new Unreadable() }
  return filesOf(names, async (name) => {
    try { return unzipSync(bytes, { filter: (file) => file.name === name })[name] } catch { throw new Unreadable() }
  })
}

/** Zip is read here. Rar, 7z and the rest need a bigger tool, which is fetched for them. */
export const openArchive = async (bytes: Uint8Array): Promise<Files> => (startsWith(bytes, 'PK') ? unzip(bytes) : (await import('./archive')).unpack(bytes))

const PICTURES: Record<string, string> = { jpg: 'image/jpeg', jpeg: 'image/jpeg', png: 'image/png', webp: 'image/webp', gif: 'image/gif', avif: 'image/avif', bmp: 'image/bmp' }
const TYPES: Record<string, string> = { ...PICTURES, svg: 'image/svg+xml', mp3: 'audio/mpeg', m4a: 'audio/mp4', ogg: 'audio/ogg', mp4: 'video/mp4', webm: 'video/webm', ttf: 'font/ttf', otf: 'font/otf', woff: 'font/woff', woff2: 'font/woff2' }
const extension = (name: string) => /\.([^./]+)$/.exec(name)?.[1].toLowerCase() ?? ''
export const typeOf = (name: string) => TYPES[extension(name)] ?? 'application/octet-stream'

const inOrder = new Intl.Collator(undefined, { numeric: true, sensitivity: 'base' })
/** The pages of a comic, in the order that a person would put them in, without what a Mac adds to an archive. */
export const picturesIn = (names: string[]) => names.filter((name) => extension(name) in PICTURES && !/(^|\/)(__MACOSX\/|\._)/.test(name)).sort(inOrder.compare)
