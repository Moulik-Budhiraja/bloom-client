// As on the Mac, count evidence from separate choices, favour recent viewing and space out very similar suggestions.
import { categories, categoryId, genres, themes } from './tasteCategories.js'

export const keyOf = (item) => item.ProviderIds && Number(item.ProviderIds.Tmdb) > 0 ? (item.Type === 'Series' ? '/tv/' : '/movie/') + Number(item.ProviderIds.Tmdb) : item.Id
const once = (items) => {
  const seen = new Set()
  return items.filter((item) => { const key = keyOf(item); if (seen.has(key)) return false; seen.add(key); return true })
}
const weight = (date, now) => date ? 0.25 + 0.75 * Math.pow(0.5, Math.max(0, now - date) / 86400000 / 35) : 0.4
const descending = (a, b) => b.score - a.score
const total = (all) => all.reduce((sum, v) => sum + v, 0)
function chance(id, now) {
  let hash = Math.floor((now - new Date(now).getTimezoneOffset() * 60000) / 86400000)
  for (let i = 0; i < id.length; i++) hash = Math.imul(hash ^ id.charCodeAt(i), 16777619)
  return ((hash >>> 0) % 20001) / 10000 - 1
}

/** Partly watched titles stay out of suggestions. Only a substantial start counts in favour of similar titles. */
export function viewing(items, history, requested, now = Date.now()) {
  const dates = new Map(), counts = new Map(), started = new Set(), liked = []
  for (const item of history) {
    const id = item.SeriesId || item.Id, data = item.UserData || {}
    if (!data.Played && !data.LastPlayedDate) continue
    counts.set(id, (counts.get(id) || 0) + 1)
    dates.set(id, Math.max(dates.get(id) || 0, Date.parse(data.LastPlayedDate) || 0))
  }
  for (const item of items) {
    const data = item.UserData || {}, key = keyOf(item), episodes = Math.max(counts.get(item.Id) || 0, item.RecursiveItemCount - data.UnplayedItemCount || 0)
    const progress = Math.max(data.PlayedPercentage || 0, 100 * data.PlaybackPositionTicks / item.RunTimeTicks || 0)
    const seen = data.Played || data.PlayCount > 1 || progress > 30 || (item.Type === 'Series' && episodes > 2)
    if (seen || progress > 0 || data.PlaybackPositionTicks > 0 || counts.has(item.Id)) started.add(key)
    if (seen || data.IsFavorite || requested.has(key)) {
      const date = dates.get(item.Id) || Date.parse(data.LastPlayedDate) || requested.get(key) || 0
      liked.push({ item, date, weight: data.IsFavorite ? 1.5 : weight(date, now) })
    }
  }
  // When a whole library was marked watched at once it counts about as much as a single title.
  liked.sort((a, b) => b.date - a.date)
  for (let i = 0; i < liked.length && liked[i].date;) {
    let j = i + 1
    while (j < liked.length && liked[j - 1].date - liked[j].date < 120000) j++
    if (j - i >= 3) for (let n = i; n < j; n++) if (liked[n].weight <= 1) liked[n].weight /= j - i
    i = j
  }
  const distinct = new Map()
  for (const choice of liked) {
    const key = keyOf(choice.item)
    if (!distinct.has(key) || distinct.get(key).weight < choice.weight) distinct.set(key, choice)
  }
  return { started, liked: Array.from(distinct.values()) }
}

/** Work out what stands out against the usual share of each category, taking only one full vote per collection. */
export function interests(liked, facts, choices) {
  const groups = new Map(), no = new Set(choices.disliked.map(categoryId)), totalWeight = total(liked.map((x) => x.weight)) || 1
  for (const { item, weight } of liked) {
    const details = facts.get(keyOf(item)) || {}, set = (item.ProviderIds && item.ProviderIds.TmdbCollection) || (details.collection && details.collection.id)
    for (const category of categories(item, details)) {
      const { kind, key } = category, id = categoryId(category)
      if (no.has(id) || (kind === 'theme' && ['Queer stories', 'Addiction'].includes(key)) || (kind === 'language' && key === 'en')) continue
      if (!groups.has(id)) groups.set(id, { category, examples: [], sets: new Map(), weight: 0, least: ['theme', 'studio'].includes(kind) ? 2 : 3 })
      const group = groups.get(id)
      if (kind === 'person' && (details.createdBy || []).concat((details.credits || {}).crew || []).some((x) => String(x.id) === key && (!x.job || x.job === 'Director'))) group.least = 2
      const collection = set ? 'set/' + set : keyOf(item), before = group.sets.get(collection) || 0
      group.weight += weight * 0.35 + Math.max(0, weight - before) * 0.65
      group.sets.set(collection, Math.max(before, weight))
      if (!before && group.examples.length < 3) group.examples.push(item)
    }
  }
  for (const category of choices.liked) {
    const id = categoryId(category)
    if (!groups.has(id)) groups.set(id, { category, examples: [], weight: 0, sets: new Map() })
    groups.get(id).explicit = true
  }
  const result = []
  groups.forEach((group) => {
    const { kind, key } = group.category, share = group.weight / totalWeight
    const usual = kind === 'genre' && genres[key] ? genres[key][2] : kind === 'theme' && themes[key] ? themes[key][1] / 1000 : kind === 'decade' ? 0.15 : kind === 'person' ? 0.001 : 0.01
    group.score = Math.sqrt(share) * Math.max(0, Math.log((share + 0.004) / (usual + 0.004)))
    if (group.explicit) group.score += 8
    if (group.explicit || group.sets.size >= group.least && group.score > 0.02) result.push(group)
  })
  return result.sort(descending)
}

// A match on a rare subject counts more than one on a common genre.
function vector(item) {
  const parts = new Map()
  for (const genre of item.Genres || []) parts.set('g/' + genre, 1)
  for (const tag of item.Tags || []) parts.set('t/' + tag.toLowerCase(), 1)
  for (const studio of (item.Studios || []).slice(0, 3)) if (studio.Name) parts.set('s/' + studio.Name, 0.7)
  if (item.ProductionYear) parts.set('y/' + Math.floor(item.ProductionYear / 10), 0.5)
  return parts
}
function likeness(a, b) {
  let sum = 0
  a.forEach((value, key) => { sum += value * (b.get(key) || 0) })
  return sum
}
function spread(ranked, compare) {
  const first = ranked.sort(descending).slice(0, 48), picks = []
  while (first.length) {
    const best = first.reduce((a, b) => a.score - (a.penalty || 0) >= b.score - (b.penalty || 0) ? a : b)
    first.splice(first.indexOf(best), 1)
    picks.push(best)
    for (const other of first) other.penalty = Math.max((other.penalty || 0) * 0.65, 1.4 * compare(best, other) ** 2)
  }
  return picks.concat(ranked.slice(48)).map((x) => x.item)
}
export class Shelf {
  constructor(items) {
    this.items = items
    const counts = new Map()
    this.vectors = new Map()
    for (const item of items) {
      const parts = vector(item)
      this.vectors.set(item.Id, parts)
      parts.forEach((v, key) => counts.set(key, 1 + (counts.get(key) || 0)))
    }
    this.vectors.forEach((parts) => {
      let length = 0
      parts.forEach((v, key) => {
        if (counts.get(key) < 2) { parts.delete(key); return }
        const value = v * Math.log1p(items.length / counts.get(key))
        parts.set(key, value)
        length += value * value
      })
      const norm = Math.sqrt(length)
      parts.forEach((value, key) => parts.set(key, value / norm))
    })
  }
  similar(item) {
    const own = this.vectors.get(item.Id)
    if (!own) return []
    const ranked = [], key = keyOf(this.items.find((x) => x.Id === item.Id))
    for (const other of this.items) {
      if (item.Id === other.Id || key === keyOf(other)) continue
      const score = likeness(own, this.vectors.get(other.Id)) + 0.02 * ((other.CommunityRating || 6.5) - 6.5)
      if (score > 0.06) ranked.push({ item: other, score })
    }
    return once(ranked.sort(descending).map((x) => x.item)).slice(0, 20)
  }
  async suggestions({ started, liked }, choices, facts, now = Date.now()) {
    // Bound comparisons on slower sets and give the remote a turn between batches.
    const seeds = liked.filter((x) => this.vectors.has(x.item.Id)).sort((a, b) => b.weight - a.weight).slice(0, 80)
    // Look up which favourites share each feature once, instead of comparing every title with all of them.
    const matches = new Map(), scores = new Float64Array(seeds.length)
    seeds.forEach(({ item, weight }, i) => {
      const interest = Math.pow(weight, 0.25)
      this.vectors.get(item.Id).forEach((v, key) => {
        if (!matches.has(key)) matches.set(key, [])
        matches.get(key).push({ i, weight: v * interest })
      })
    })
    const judge = feedback(choices), ranked = []
    let since = Date.now()
    for (const item of this.items) {
      if (Date.now() - since > 12) { await new Promise((done) => setTimeout(done, 0)); since = Date.now() }
      if (started.has(keyOf(item))) continue
      const preference = judge(item, facts.get(keyOf(item)))
      if (preference < 0) continue
      const parts = this.vectors.get(item.Id)
      scores.fill(0)
      parts.forEach((v, key) => {
        const list = matches.get(key)
        if (list) for (const { i, weight } of list) scores[i] += v * weight
      })
      const closest = scores.sort().slice(-6)
      // Without subjects or ratings keep the order the server supplied.
      const daily = parts.size || item.CommunityRating ? 0.05 * chance(item.Id, now) : 0
      const score = preference + 5 * total(closest) / (closest.length || 1) + 0.08 * ((item.CommunityRating || 6.5) - 6.5) + daily
      ranked.push({ item, score, parts })
    }
    const picks = once(spread(ranked, (a, b) => likeness(a.parts, b.parts)))
    // Start each collection with the earliest unseen film. Short extras come last.
    const groups = new Map(), first = [], rest = [], shorts = []
    for (const item of picks) {
      const set = item.ProviderIds && item.ProviderIds.TmdbCollection
      if (item.Type === 'Movie' && item.RunTimeTicks > 0 && item.RunTimeTicks < 35 * 60 * 10000000) shorts.push(item)
      else if (!set) first.push(item)
      else {
        if (!groups.has(set)) { const parts = []; groups.set(set, parts); first.push(parts) }
        groups.get(set).push(item)
      }
    }
    groups.forEach((parts) => { parts.sort((a, b) => (a.PremiereDate || '9').localeCompare(b.PremiereDate || '9')); rest.push(...parts.slice(1)) })
    return first.map((item) => Array.isArray(item) ? item[0] : item).concat(rest, shorts).slice(0, 48)
  }
}

function feedback(choices) {
  const yes = new Set(choices.liked.map(categoryId)), no = new Set(choices.disliked.map(categoryId))
  if (!yes.size && !no.size) return () => 0
  return (item, facts) => {
    let score = 0
    for (const category of categories(item, facts)) {
      const id = categoryId(category)
      if (no.has(id)) return -1
      if (yes.has(id)) score += 2
    }
    return score
  }
}

export function rankSeerr(items, liked, facts, choices, taken, now = Date.now(), boost = new Map()) {
  const profile = new Map(), judge = feedback(choices), ranked = [], whole = total(liked.map((x) => x.weight)) || 1
  const add = (key, weight) => profile.set(key, (profile.get(key) || 0) + weight / whole)
  for (const { item, weight } of liked) {
    const details = facts.get(keyOf(item)), year = item.ProductionYear || Number(((details && (details.releaseDate || details.firstAirDate)) || '').slice(0, 4))
    for (const category of categories(item, details)) if (category.kind !== 'decade') add(categoryId(category), weight)
    if (year) for (let offset = -10; offset <= 10; offset++) add(year + offset, weight * (1 - Math.abs(offset) / 11))
    add(item.Type, weight)
  }
  for (const item of items) {
    const raw = item.Seerr || item, type = item.Type || (raw.mediaType === 'tv' ? 'Series' : 'Movie'), key = item.Id ? keyOf(item) : '/' + raw.mediaType + '/' + raw.id
    const status = (raw.mediaInfo || {}).status, date = raw.releaseDate || raw.firstAirDate
    if (status >= 2 && status <= 6 || date && Date.parse(date) > now) continue
    if (taken.has(key) || raw.adult || !['Movie', 'Series'].includes(type) || raw.mediaType === 'person') continue
    const details = Object.assign({}, raw, facts.get(key)), own = item.Type ? item : { Type: type }
    const preference = judge(own, details)
    if (preference < 0) continue
    const votes = raw.voteCount || 0, quality = ((raw.voteAverage || 0) * votes + 6.3 * 300) / (votes + 300)
    const year = own.ProductionYear || Number((details.releaseDate || details.firstAirDate || '').slice(0, 4))
    let score = preference + 1.55 * Math.log1p(boost.get(key) || 0) + 0.75 * Math.log10(1 + Math.min(votes, 15000)) + 0.5 * (quality - 6.3) + 2.4 * (profile.get(year) || 0)
    if (liked.length) score += 0.1 * Math.log((profile.get(type) || 0) + 0.03)
    const matches = new Set()
    for (const category of categories(own, details)) {
      const id = categoryId(category)
      if (category.kind === 'genre') matches.add(id)
      if (category.kind !== 'decade') score += 2 * (profile.get(id) || 0)
    }
    ranked.push({ item, score: score + 0.12 * chance(key, now), matches, type })
  }
  return spread(ranked, (a, b) => {
    if (a.type !== b.type) return 0
    let same = 0
    a.matches.forEach((id) => { if (b.matches.has(id)) same++ })
    return same / (a.matches.size + b.matches.size - same || 1)
  })
}
