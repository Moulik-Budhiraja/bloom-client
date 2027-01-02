// Category names and keys match the ones on the Mac. An address names a category, never an API path to fetch.
import { genres, languageName, sources, studios, themes } from './tasteCategories.js'

export { categoryId } from './tasteCategories.js'
const names = { forYou: 'For you', new: 'New', popular: 'Popular', coming: 'Coming soon', missing: 'Missing from your collections' }
type Feed = keyof typeof names
export interface Category {
  kind: Feed | 'theme' | 'genre' | 'studio' | 'person' | 'decade' | 'language' | 'mix' | 'because'
  key: string
  name: string
  picture?: string
}
export interface Source { path: string; type?: 'movie' | 'tv'; query?: Record<string, string | number> }
export const feeds = Object.fromEntries(Object.entries(names).map(([kind, name]) => [kind, { kind, name, key: '' }])) as Record<Feed, Category>
export const isTaste = ({ kind }: Category) => ['theme', 'genre', 'studio', 'person', 'decade', 'language'].includes(kind)

export function categoryHash({ kind, key, name, picture }: Category): string {
  const query = new URLSearchParams()
  if (key) query.set('key', key)
  if (kind === 'person' || kind === 'because') query.set('name', name)
  if (kind === 'person' && picture) query.set('picture', picture)
  return '#/category/' + kind + (query.toString() ? '?' + query : '')
}
const decade = (key: string) => /^(?:18|19|20)\d0$/.test(key)
export function parseCategory(hash: string): Category | null {
  const match = /^#?\/?category\/([a-zA-Z]+)(?:\?(.*))?$/.exec(hash)
  if (!match) return null
  const kind = match[1], query = new URLSearchParams(match[2]), key = query.get('key') ?? '', name = query.get('name')?.trim(), picture = query.get('picture')
  if (!key && Object.hasOwn(feeds, kind)) return feeds[kind as Feed]
  if (kind === 'theme' && Object.hasOwn(themes, key) || kind === 'genre' && Object.hasOwn(genres, key)) return { kind, key, name: key }
  if (kind === 'studio' && Object.hasOwn(studios, key)) return { kind, key, name: studios[key] }
  if (kind === 'language' && /^[a-z]{2,3}$/.test(key)) return { kind, key, name: 'In ' + languageName(key) }
  if (kind === 'decade' && decade(key)) return { kind, key, name: key + 's' }
  if (kind === 'mix') {
    const [genre, year, ...rest] = key.split('/')
    if (!rest.length && Object.hasOwn(genres, genre) && decade(year)) return { kind, key, name: year + 's ' + genre.toLowerCase() }
  }
  if (!name || name.length > 500) return null
  if (kind === 'because' && /^\/(?:movie|tv)\/[1-9]\d*$/.test(key)) return { kind, key, name }
  if (kind === 'person' && /^[1-9]\d*$/.test(key)) return { kind, key, name, ...picture && /^\/[\w.-]+$/.test(picture) && { picture } }
  return null
}

export function categorySources(category: Category, now = Date.now()): Source[] {
  const { kind, key } = category
  if (kind === 'popular' || kind === 'forYou') return [{ path: '/discover/trending' }]
  if (kind === 'missing') return []
  if (kind === 'because') return /^\/(?:movie|tv)\/[1-9]\d*$/.test(key) ? [{ type: key.startsWith('/tv/') ? 'tv' : 'movie', path: key + '/recommendations' }] : []
  if (kind === 'mix') {
    const [genre, year] = key.split('/')
    if (!Object.hasOwn(genres, genre) || !decade(year)) return []
    const years = sources({ kind: 'decade', key: year, name: year })
    return sources({ kind: 'genre', key: genre, name: genre }).map((source) => ({ ...source, query: { ...years.find((one) => one.type === source.type)?.query, ...source.query } }))
  }
  if (kind === 'new' || kind === 'coming') return (['movie', 'tv'] as const).map((type) => {
    const path = type === 'movie' ? '/discover/movies' : '/discover/tv', date = type === 'movie' ? 'primaryReleaseDate' : 'firstAirDate'
    const day = (ago: number) => new Date(now - 86_400_000 * ago).toISOString().slice(0, 10)
    return kind === 'coming' ? { type, path: path + '/upcoming' } : { type, path, query: { sortBy: 'popularity.desc', [date + 'Gte']: day(150), [date + 'Lte']: day(0), voteCountGte: 20 } }
  })
  return sources(category)
}
