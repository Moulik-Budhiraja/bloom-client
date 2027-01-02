export interface Ratings { critics?: number; audience?: number; imdb?: number }
interface Tomatoes { criticsScore?: number; audienceScore?: number }
interface Combined { rt?: Tomatoes; imdb?: { criticsScore?: number; criticsScoreCount?: number } }

const percent = (n?: number) => typeof n === 'number' && n >= 0 && n <= 100 ? Math.round(n) : undefined
const score = (n?: number) => typeof n === 'number' && n > 0 && n <= 10 ? n : undefined

export async function ratings(path: string, get: <T>(path: string) => Promise<T>): Promise<Ratings> {
  let rt: Tomatoes | undefined, imdb: number | undefined
  if (path.startsWith('/movie/')) {
    try {
      const combined = await get<Combined>(path + '/ratingscombined')
      rt = combined.rt
      if (combined.imdb?.criticsScoreCount !== 0) imdb = score(combined.imdb?.criticsScore)
    } catch (error) {
      // Older versions of Seerr have only the Rotten Tomatoes endpoint.
      if (![400, 404, 405].includes((error as { status?: number }).status ?? 0)) throw error
    }
  }
  if (!rt && !imdb) rt = await get<Tomatoes>(path + '/ratings')
  return { critics: percent(rt?.criticsScore), audience: percent(rt?.audienceScore), imdb }
}

export const isIMDbId = (id?: string): id is string => !!id && /^tt\d{7,10}$/.test(id)

/** Seerr has no IMDb scores for shows. Only the public ID is sent when the viewer asks. */
export async function imdbRating(id: string, isShow: boolean, signal: AbortSignal): Promise<number> {
  if (!isIMDbId(id)) throw Error('Invalid IMDb ID')
  const reply = await fetch(`https://v3-cinemeta.strem.io/meta/${isShow ? 'series' : 'movie'}/${id}.json`, {
    signal, credentials: 'omit', redirect: 'error', referrerPolicy: 'no-referrer',
  })
  const meta = reply.ok && (await reply.json())?.meta
  const value = meta?.imdb_id === id && typeof meta.imdbRating === 'string' && score(Number(meta.imdbRating))
  if (!value) throw Error('No IMDb rating')
  return value
}
