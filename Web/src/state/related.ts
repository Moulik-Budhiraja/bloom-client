// The same inputs and scoring as Taste.related on the Mac, with the library copy winning a match.
import type { Client } from '../api/client'
import { distinct, listed, pathFor, type SeerrTitle } from '../api/listing'
import type { Item } from '../api/types'
import { client } from './accounts'
import { owned } from './discovery'
import { details, seerrGet, similarSeerr } from './seerr'
import { genres } from './tasteCategories.js'
import { isDismissed, tasteCatalog } from './taste'

const genreIds = new Map(Object.entries(genres).map(([name, [movie, show]]) => [name.toLowerCase(), movie ?? show!]))
for (const [name, id] of Object.entries({ documentary: 99, thriller: 53, western: 37, 'tv movie': 10770, 'action & adventure': 10759, news: 10763, 'sci-fi & fantasy': 10765, soap: 10766, talk: 10767, 'war & politics': 10768 })) genreIds.set(name, id)

function series(name: string) {
  const full = name.toLowerCase(), stem = full.split(/:|–| - /, 1)[0].trim()
  const plain = stem.replace(/ (?:part |vol\.? |volume |chapter )?(?:[1-9]|i{1,3}|iv|vi{0,3}|ix)$/, '').replace(/,$/, '')
  const prefix = full.split(/ (?:and|&) /, 1)[0]
  const words = prefix.split(' ').filter((word) => !/^(a|an|the|of|and|in|on|to|for|with|my|is)$/.test(word))
  const group = prefix !== full && words.length > 1 && words.join('').length > 7 ? prefix : ''
  return { full, stem, plain, group }
}

type Name = ReturnType<typeof series>
function sameSeries(a: Name, b: Name) {
  if (a.stem === b.stem || a.plain.length > 3 && a.plain === b.plain || !!a.group && a.group === b.group) return true
  const [short, long] = a.full.length < b.full.length ? [a.full, b.full] : [b.full, a.full]
  return short.length > 3 && long.startsWith(short) && !/[\p{L}\p{N}]/u.test(long[short.length])
}

interface Subject { name: string; total: number; titles: Item[] }
interface Pick { item: Item; score: number; quality: number; part: boolean; name: Name }
export function rankedRelated(item: Item, library: Item[], recommended: Item[], parts: Item[], subjects: Subject[]) {
  const seed = item.Seerr!, show = item.Type === 'Series', year = item.ProductionYear ?? 0, name = series(item.Name ?? '')
  const tags = new Map<string, number>(), shares = new Map<string, number>(), places = new Map<string, number>()
  const own = new Set(seed.genreIds), family = new Set(parts.map(pathFor))
  const found = new Map<string, Item>(), copies = new Map<string, Item>()
  for (const subject of subjects) {
    const weight = Math.max(0, Math.log((show ? 6000 : 12000) / Math.max(20, subject.total)))
    const word = subject.name.toLowerCase()
    tags.set(word, Math.max(weight, tags.get(word) ?? 0))
    for (const one of subject.titles) {
      const id = pathFor(one)
      shares.set(id, (shares.get(id) ?? 0) + weight)
      found.set(id, one)
    }
  }
  const most = Math.max(.001, [...tags.values()].reduce((sum, weight) => sum + weight, 0))
  recommended.forEach((one, i) => {
    const id = pathFor(one)
    found.set(id, one)
    if (!places.has(id)) places.set(id, i)
  })
  for (const one of parts) found.set(pathFor(one), one)
  for (const one of library) if (one.Type === item.Type && pathFor(one)) copies.set(pathFor(one), one)
  const picks: Pick[] = [], self = pathFor(item)
  for (const id of new Set([...found.keys(), ...copies.keys()])) {
    const copy = copies.get(id), remote = found.get(id), data = remote?.Seerr, pick = copy ?? remote
    if (!pick || id === self || item.Type !== pick.Type || !copy && (!data?.posterPath || data.mediaInfo?.status === 6 || isDismissed(pick))) continue
    let share = shares.get(id) ?? 0
    if (copy) {
      const words = new Set(copy.Tags?.map((word) => word.toLowerCase()))
      share = [...words].reduce((sum, word) => sum + (tags.get(word) ?? 0), 0) * (14 / Math.max(14, words.size)) ** .7
    }
    const other = new Set(data ? data.genreIds : copy?.Genres?.flatMap((genre) => genreIds.get(genre.toLowerCase()) ?? []))
    const overlap = [...other].filter((genre) => own.has(genre)).length
    const common = overlap / Math.max(1, own.size + other.size - overlap)
    if (!data && !share && common < .5) continue
    const votes = data ? data.voteCount ?? 0 : 8000, count = data ? votes : 2000
    const quality = .25 * ((data ? data.voteAverage ?? 0 : copy?.CommunityRating ?? 6.3) - 6.3) * count / (count + 300)
    const place = places.get(id), part = family.has(id)
    let score = 2.2 * Math.sqrt(Math.min(1, share / most)) + common + quality
    if (place != null) score += 1 / (1 + place / 10)
    score += .3 * Math.min(1.5, Math.log10(1 + votes) - 2.5) - .012 * Math.min(40, Math.abs((remote?.ProductionYear ?? copy?.ProductionYear ?? year) - year))
    if (part) score += 1.2
    if (data && data.originalLanguage !== seed.originalLanguage) score -= .3
    picks.push({ item: pick, score, quality, part, name: series(pick.Name ?? '') })
  }

  // Limit the pairwise comparisons on big libraries. Keep one representative per other franchise.
  const kept: Pick[] = [], counts = [0, 0]
  for (const pick of picks.sort((a, b) => b.score - a.score || a.item.Id.localeCompare(b.item.Id))) {
    if (++counts[Number(!!pick.item.Seerr)] > 150) continue
    const i = pick.part || sameSeries(pick.name, name) ? -1 : kept.findIndex((one) => !one.part && sameSeries(one.name, pick.name))
    if (i < 0) kept.push(pick)
    else if (pick.score > kept[i].score - .5 && pick.quality > kept[i].quality + .02) kept[i] = { ...pick, score: kept[i].score }
  }

  const here = kept.filter((one) => !one.item.Seerr), away = kept.filter((one) => one.item.Seerr), mix: Item[] = []
  while (mix.length < 20 && (here.length || away.length)) {
    let local = !away.length || !!here.length && here[0].score >= away[0].score
    const last = mix.slice(-3)
    if (last.length === 3 && last.every((one) => !one.Seerr === local) && (local ? away : here)[0]?.score >= .45 * kept[0].score) local = !local
    mix.push((local ? here : away).shift()!.item)
  }
  return mix
}

const subjectsByAccount = new WeakMap<Client, Map<string, Promise<Subject>>>()
async function neighbors(owner: Client, seed: Item) {
  const cache = subjectsByAccount.get(owner) ?? new Map<string, Promise<Subject>>()
  subjectsByAccount.set(owner, cache)
  const show = seed.Type === 'Series', path = show ? '/discover/tv' : '/discover/movies'
  const jobs = (seed.Seerr?.keywords ?? []).filter((one) => one.name && one.id > 0).slice(0, 14).map((word) => {
    const key = path + '/' + word.id
    const old = cache.get(key)
    if (old) return old
    const job = seerrGet<{ totalResults?: number; results: SeerrTitle[] }>(path, { sortBy: 'vote_count.desc', keywords: word.id }).then(({ totalResults, results }) => ({
      name: word.name!, total: totalResults ?? results.length, titles: distinct(results.map((one) => listed(one, show ? 'tv' : 'movie'))),
    }))
    if (cache.size >= 400) cache.clear()
    cache.set(key, job)
    job.catch(() => cache.delete(key))
    return job
  })
  return (await Promise.allSettled(jobs)).flatMap((one) => one.status === 'fulfilled' ? [one.value] : [])
}

export async function related(owner: Client, item: Item) {
  const catalog = await tasteCatalog(owner).catch(() => [] as Item[])
  if (client.peek() !== owner) throw Error('The account changed.')
  const source = pathFor(item) ? item : catalog.find((one) => one.Id === item.Id) ?? item
  const seed = source.Seerr ? source : listed(await details(source), source.Type === 'Series' ? 'tv' : 'movie')
  if (!seed || client.peek() !== owner) throw Error('No details for this title.')
  const collection = seed.Seerr?.collection
  const [first, next, parts, words] = await Promise.all([
    similarSeerr(seed), similarSeerr(seed, 2),
    collection?.id ? seerrGet<{ parts?: SeerrTitle[] }>('/collection/' + collection.id).then((info) =>
      distinct((info.parts ?? []).map((one) => listed(one))).sort((a, b) => (a.PremiereDate || '9').localeCompare(b.PremiereDate || '9'))).catch(() => []) : [],
    neighbors(owner, seed),
  ])
  if (client.peek() !== owner) throw Error('The account changed.')
  const items = rankedRelated(seed, catalog, [...first, ...next], parts, words)
  return { parts: item.Seerr && parts.length > 1 ? parts.map(owned(catalog)) : [], items }
}

export function outsideCollection(item: Item, parts: Item[], items: Item[]) {
  const skip = new Set([item, ...parts].map((one) => pathFor(one) || one.Id))
  return items.filter((one) => !skip.has(pathFor(one) || one.Id) && !isDismissed(one)).slice(0, 20)
}
