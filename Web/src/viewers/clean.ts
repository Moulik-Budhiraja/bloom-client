// Makes a chapter safe to show. A book is a file from somewhere, so only what's on these lists is copied out of it: no scripts, no forms, no frames, and nothing that would load from the web.
import { fragmentOf, ownCss, resolve, textOf } from './epub'
import { typeOf, type Files } from './files'

const list = (text: string) => new Set(text.split(' '))
const HTML = list('a abbr acronym address article aside audio b bdi bdo big blockquote br caption center cite code col colgroup data dd del details dfn dir div dl dt em figcaption figure font footer h1 h2 h3 h4 h5 h6 header hgroup hr i img ins kbd li main mark menu nav ol p pre q rb rp rt rtc ruby s samp section small span strike strong sub summary sup table tbody td tfoot th thead time tr tt u ul var video wbr')
const SVG = list('svg g defs symbol use path rect circle ellipse line polyline polygon text tspan textPath image clipPath mask pattern linearGradient radialGradient stop filter title desc a marker switch')
const MATH = list('math maction menclose merror mfenced mfrac mi mmultiscripts mn mo mover mpadded mphantom mprescripts mroot mrow ms mspace msqrt mstyle msub msubsup msup mtable mtd mtext mtr munder munderover none semantics')
/** These go with everything that's in them. Any other tag that isn't known leaves what's in it behind. */
const GONE = list('script style link meta title base head template iframe frame frameset object embed applet param select textarea input button datalist map area dialog portal foreignobject annotation annotation-xml animate animatemotion animatetransform set handler listener')
const ATTRIBUTES = list('id class lang dir title alt width height colspan rowspan headers scope span start reversed value type align valign border cellpadding cellspacing bgcolor color face size clear nowrap noshade datetime cite summary abbr hidden open role controls loop')
const XHTML = 'http://www.w3.org/1999/xhtml', SVGS = 'http://www.w3.org/2000/svg', MATHS = 'http://www.w3.org/1998/Math/MathML', XLINK = 'http://www.w3.org/1999/xlink'

/** Where a link in the book goes: to a spot in one of its files, or out to the web. */
export type Target = { file: string; fragment: string } | { address: string }
export interface Chapter { root: Record<string, string>; body: Record<string, string>; sheets: string[]; content: DocumentFragment; links: WeakMap<Element, Target> }

/** Most books are strict XHTML. One with a mistake in it is read the way browsers read any page. */
function parse(text: string): Document {
  const named = text.replace(/&([a-z][a-z\d]*);/gi, (whole, name) => (/^(amp|lt|gt|quot|apos)$/.test(name) ? whole : character(whole)))
  const strict = new DOMParser().parseFromString(named, 'application/xhtml+xml')
  return strict.querySelector('parsererror') || !strict.querySelector('body') ? new DOMParser().parseFromString(text, 'text/html') : strict
}
const characters = new Map<string, string>()
function character(name: string): string {
  if (!characters.has(name)) characters.set(name, new DOMParser().parseFromString(name, 'text/html').body.textContent ?? '')
  return characters.get(name)!
}

/** Reads a chapter into nodes of the document it'll be shown in. `link` gives the address of another file of the book. */
export async function readChapter(document: Document, name: string, files: Files, link: (file: string) => Promise<string | null>): Promise<Chapter> {
  const source = parse(textOf(await files.read(name))), later: Promise<unknown>[] = [], links = new WeakMap<Element, Target>()
  const css = (text: string) => ownCss(text, name, files, link)

  const sheets = await Promise.all([...source.querySelectorAll('link, style')].map(async (one) => {
    if (one.localName === 'style') return css(one.textContent ?? '')
    const file = /(^|\s)stylesheet(\s|$)/i.test(one.getAttribute('rel') ?? '') && !/alternate/i.test(one.getAttribute('rel') ?? '') ? resolve(one.getAttribute('href') ?? '', name) : null
    if (!file || file === name || !files.has(file)) return ''
    const text = await ownCss(textOf(await files.read(file)), file, files, link), media = one.getAttribute('media')
    return media && media !== 'all' ? `@media ${media}{${text}}` : text
  }))

  const point = (made: Element, reference: string) => {
    const file = resolve(reference, name)
    if (file !== null) links.set(made, { file, fragment: fragmentOf(reference) })
    else if (/^(https?|mailto|tel):/i.test(reference.trim())) links.set(made, { address: reference.trim() }); else return
    made.setAttribute('href', '#')
  }
  const show = (made: Element, attribute: string, reference: string | null) => {
    const file = reference && !/^data:/i.test(reference) ? resolve(reference, name) : null
    if (reference && /^data:(image|audio|video)\//i.test(reference.trim())) made.setAttribute(attribute, reference.trim())
    else if (file) later.push(link(file).then((address) => { if (address) made.setAttribute(attribute, address) }))
  }
  const styled = (made: Element, style: string | null) => { if (style) later.push(css(style).then((text) => made.setAttribute('style', text))) }

  function copy(from: Node, into: Node) {
    for (const node of from.childNodes) {
      if (node.nodeType === Node.TEXT_NODE || node.nodeType === Node.CDATA_SECTION_NODE) { into.appendChild(document.createTextNode(node.nodeValue ?? '')); continue }
      if (!(node.nodeType === Node.ELEMENT_NODE)) continue
      const old = node as Element, tag = old.localName, space = old.namespaceURI
      if (GONE.has(tag.toLowerCase())) continue
      const isKnown = space === XHTML ? HTML.has(tag) : space === SVGS ? SVG.has(tag) || /^fe(?!Image)[A-Z]/.test(tag) : space === MATHS && MATH.has(tag)
      if (!isKnown) { copy(old, into); continue }
      const made = document.createElementNS(space, tag), reference = old.getAttribute('href') ?? old.getAttributeNS(XLINK, 'href')
      for (const { localName, prefix, value } of old.attributes) {
        const key = localName.toLowerCase()
        if (space === XHTML ? !(ATTRIBUTES.has(key) || key.startsWith('aria-')) : key.startsWith('on') || key === 'href' || key === 'src' || key === 'style' || prefix || /url\s*\((?!\s*["']?#)|script:/i.test(value)) continue
        try { made.setAttribute(localName, value) } catch { /* Not a name that an attribute may have. */ }
      }
      const language = old.getAttribute('xml:lang')
      if (language) made.setAttribute('lang', language)
      if (tag === 'a' && !made.id && old.getAttribute('name')) made.id = old.getAttribute('name')!
      if (tag === 'a' && reference) point(made, reference)
      else if (space === SVGS && tag === 'image') show(made, 'href', reference)
      else if (space === SVGS && reference?.startsWith('#')) made.setAttribute('href', reference)
      else if (space === XHTML && (tag === 'img' || tag === 'audio' || tag === 'video')) show(made, 'src', old.getAttribute('src') ?? old.querySelector('source')?.getAttribute('src') ?? null)
      styled(made, old.getAttribute('style'))
      into.appendChild(made)
      copy(old, made)
    }
  }
  const content = document.createDocumentFragment(), body = source.querySelector('body')
  if (body) copy(body, content)
  await Promise.all(later)
  const outer = (element: Element | null) => Object.fromEntries(['id', 'class', 'lang', 'dir'].flatMap((key) => { const value = element?.getAttribute(key) ?? (key === 'lang' ? element?.getAttribute('xml:lang') : null); return value ? [[key, value]] : [] }))
  return { root: outer(source.documentElement), body: { ...outer(body), ...(body?.getAttribute('style') ? { style: await css(body.getAttribute('style')!) } : {}) }, sheets: sheets.filter(Boolean), content, links }
}

/** Addresses for the files of a book, for as long as it's open. */
export function addresses(files: Files) {
  const known = new Map<string, Promise<string | null>>()
  let isOver = false
  const link = (file: string) => {
    if (!known.has(file)) known.set(file, files.has(file) ? files.read(file).then((bytes) => (isOver ? null : URL.createObjectURL(new Blob([bytes as Uint8Array<ArrayBuffer>], { type: typeOf(file) }))), () => null) : Promise.resolve(null))
    return known.get(file)!
  }
  const drop = (file: string) => { known.get(file)?.then((address) => { if (address) URL.revokeObjectURL(address) }); known.delete(file) }
  /** Lets go of everything but these. */
  const keep = (wanted: string[]) => { for (const file of [...known.keys()]) if (!wanted.includes(file)) drop(file) }
  return { link, keep, forget: () => { isOver = true; keep([]) } }
}
