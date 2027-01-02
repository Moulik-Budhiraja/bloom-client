// One view of the library for recommendations and Explore. The TV and web share the catalog of subjects and the ranking rules.
import type { Client } from '../api/client'
import { listed, type SeerrTitle } from '../api/listing'
import type { Item } from '../api/types'
import { client } from './accounts'
import { categoryId, categorySources, isTaste, type Category, type Source } from './categories'
import { requestPath, requests, seerrGet, seerrUser } from './seerr'
import { disk } from './storage'
import { feedback, refreshTaste, tasteRevision } from './taste-feedback'
import { categories, genres, languageName, studios, themes } from './tasteCategories.js'
import { interests, keyOf, rankSeerr, Shelf, viewing, type Facts, type Interest } from './tasteRanking.js'

export { categoryId, categorySources, isTaste, type Category, type Source } from './categories'
export { likes, vote, isDismissed, dismiss, refreshTaste, tasteRevision } from './taste-feedback'
export { keyOf } from './tasteRanking.js'

interface State {
  owner: Client
  catalog: Item[]
  items: Item[]
  history: Item[]
  historyDate: number
  historyJob?: Promise<void>
  shelf?: Shelf
  loading?: Promise<Item[]>
  loaded: number
  requested: Map<string, number>
  taken: Set<string>
  facts: Map<string, ReturnType<typeof factsFor>>
  saved: Promise<void>
  learning?: Promise<void>
  viewers: Set<{ active: () => boolean; draw: () => void }>
  groups?: Map<string, Item[]>
  collected: Map<string, Set<string>>
  collecting?: Promise<void>
  portraits: Map<string, string>
}
const states = new WeakMap<Client, State>()
const factsKey = (owner: Client) => owner.accountKey + '/taste/facts'
const active = (state: State) => state.owner === client.peek()
function stateOf(from: Client): State {
  // A prefetch has a wrapper around its owner that lets a few requests through at a time.
  const here = client.peek(), owner = here && Object.getPrototypeOf(from) === here ? here : from
  const old = states.get(owner)
  if (old) return old
  const facts: State['facts'] = new Map()
  const saved = disk.read<[string, ReturnType<typeof factsFor>][]>(factsKey(owner)).then((all) => {
    for (const [key, details] of all ?? []) if (details.date > Date.now() - 120 * 86_400_000) facts.set(key, details)
  })
  const state: State = { owner, catalog: [], items: [], history: [], historyDate: 0, loaded: 0, requested: new Map(), taken: new Set(), facts, saved, viewers: new Set(), collected: new Map(), portraits: new Map() }
  states.set(owner, state)
  return state
}

/** Many library cards omit provider IDs. Reuse the catalog already fetched for this account. */
export function catalogSeries(owner: Client, id: string) {
  return states.get(owner)?.items.find((one) => one.Type === 'Series' && one.Id === id)
}

export function invalidateTaste() {
  const owner = client.peek(), state = owner && states.get(owner)
  if (state) { state.loaded = state.historyDate = 0; state.loading = state.historyJob = undefined }
}

/** Search and recommendations share the same library and in-flight request, even when the first reader was a prefetch. */
export async function catalogWithSets(from: Client): Promise<Item[]> {
  const state = stateOf(from)
  if (!active(state)) return []
  if (Date.now() - state.loaded < 60_000) return state.catalog
  if (state.loading) return state.loading
  const job: Promise<Item[]> = from.items({
    includeItemTypes: 'Movie,Series,BoxSet', recursive: true, sortBy: 'SortName', collapseBoxSetItems: false, enableTotalRecordCount: false,
    fields: 'PrimaryImageAspectRatio,OriginalTitle,ProviderIds,Genres,Tags,Studios,DateCreated,RecursiveItemCount',
  }).then(({ Items }) => {
    if (!active(state)) return []
    if (state.loading !== job) return state.loading ?? state.catalog
    state.catalog = Items
    state.items = Items.filter((item) => (item.Type === 'Movie' || item.Type === 'Series') && item.LocationType !== 'Virtual')
    state.groups = undefined
    state.shelf = undefined
    state.loaded = Date.now()
    return Items
  })
  state.loading = job
  try { return await job } finally { if (state.loading === job) state.loading = undefined }
}

export async function tasteCatalog(from: Client): Promise<Item[]> {
  const state = stateOf(from)
  await catalogWithSets(from)
  return active(state) ? state.items : []
}

/** Only recommendations need episode history. Search and matching a remote listing should never have to wait for it. */
async function refreshHistory(from: Client) {
  const state = stateOf(from)
  if (!active(state) || Date.now() - state.historyDate < 60_000) return
  if (state.historyJob) return state.historyJob
  const job: Promise<void> = from.items({
    includeItemTypes: 'Movie,Episode', recursive: true, isPlayed: true, sortBy: 'DatePlayed', sortOrder: 'Descending',
    limit: 300, enableTotalRecordCount: false, fields: '', enableImages: false,
  }).then(({ Items }) => {
    if (!active(state)) return
    if (state.historyJob !== job) return state.historyJob
    state.history = Items
    state.historyDate = Date.now()
  }).catch(() => { /* The library still knows which titles were watched. */ })
  state.historyJob = job
  try { await job } finally { if (state.historyJob === job) state.historyJob = undefined }
}
const shelf = (state: State) => state.shelf ??= new Shelf(state.items)

function profile({ items, history, requested }: State) {
  const keys = new Set(items.map(keyOf)), all = items.slice()
  for (const key of requested.keys()) if (!keys.has(key)) all.push({ Id: key, Type: key.startsWith('/movie/') ? 'Movie' : 'Series' })
  return viewing(all, history, requested)
}

export async function tasteSuggestions(from: Client): Promise<Item[]> {
  const state = stateOf(from)
  await Promise.all([tasteCatalog(from).catch(() => []), refreshHistory(from), state.saved, refreshTaste(false)])
  if (!active(state)) return []
  if (!state.items.length) return from.suggestions('Movie,Series')
  const items = await shelf(state).suggestions(profile(state), feedback(state.owner).choices.value, state.facts)
  return active(state) ? items : []
}
export async function tasteSimilar(from: Client, item: Item): Promise<Item[]> {
  // A speculative look at one title mustn't start a library scan.
  const state = stateOf(from), matches = state.items.length ? shelf(state).similar(item) : []
  return matches.length ? matches : from.similar(item)
}

async function requestsFor(state: State) {
  const user = seerrUser.peek()
  if (!user) { state.requested.clear(); state.taken.clear(); return }
  const found = await requests().catch(() => null)
  if (!found || !active(state) || user.id !== seerrUser.peek()?.id) return
  state.requested.clear()
  state.taken.clear()
  for (const one of found) {
    const key = requestPath(one)
    if (!key || one.status === 3) continue
    state.taken.add(key)
    // A manager sees everybody's requests. Only their own say something about what they like.
    if (one.requestedBy?.id === user.id) state.requested.set(key, Math.max(state.requested.get(key) ?? 0, Date.parse(one.createdAt ?? '') || 0))
  }
}
async function prepare(from: Client) {
  const state = stateOf(from)
  if (active(state)) await Promise.all([tasteCatalog(from).catch(() => []), refreshHistory(from), state.saved, refreshTaste(false), requestsFor(state)])
  return state
}

/** Keep only the bits the library doesn't have, not each title's request history and all the credits. */
function factsFor({ id, name, title, originalLanguage, releaseDate, firstAirDate, backdropPath, keywords, genres, productionCompanies, collection, credits, createdBy }: SeerrTitle) {
  return {
    id, name, title, originalLanguage, releaseDate, firstAirDate, backdropPath, keywords, genres, productionCompanies, collection, createdBy, date: Date.now(),
    credits: { cast: credits?.cast?.slice(0, 4), crew: credits?.crew?.filter((person) => person.job === 'Director') },
  }
}

/** Fill in the subjects and people for what this account likes, two at a time, and remember them for the next visit. */
async function learn(state: State) {
  if (state.learning) return state.learning
  // Opening Your taste from Explore can replace the first viewer while a request is in flight.
  const watching = () => [...state.viewers].some((viewer) => viewer.active())
  const wanted = profile(state).liked.sort((a, b) => b.weight - a.weight).slice(0, 260).map(({ item }) => keyOf(item)).filter((path) => /^\/(?:tv|movie)\/\d+$/.test(path) && !state.facts.has(path))
  let count = 0
  const worker = async () => {
    while (active(state) && seerrUser.peek() && watching() && wanted.length) {
      const path = wanted.shift()!
      try {
        const facts = await seerrGet<SeerrTitle>(path)
        if (!active(state)) return
        if (facts.id !== Number(path.split('/')[2])) continue
        state.facts.set(path, factsFor(facts))
        if (++count === 12 || count % 40 === 0) {
          state.groups = undefined
          for (const viewer of state.viewers) if (viewer.active()) viewer.draw()
        }
      } catch (e) { if ((e as { status?: number }).status !== 404) return }
    }
  }
  if (!wanted.length) return
  state.learning = Promise.all([worker(), worker()]).then(() => {
    state.groups = undefined
    if (active(state) && count) disk.write(factsKey(state.owner), [...state.facts].slice(-400))
  }).finally(() => { state.learning = undefined })
  return state.learning
}

function personal(state: State): Interest[] {
  const found = interests(profile(state).liked, state.facts, feedback(state.owner).choices.value)
  return found.filter((one) => isTaste(one.category)).map((one) => {
    const { category } = one, picture = state.portraits.get(category.key)
    return category.kind === 'person' && !category.picture && picture ? { ...one, category: { ...category, picture } } : one
  })
}

/** Show what's known first. The details that make themes and people possible arrive later. */
export async function tasteTiles(from: Client, draw: (groups: Interest[], facts: Facts) => void, keepGoing: () => boolean) {
  const state = await prepare(from)
  if (!active(state) || !keepGoing()) return
  draw(personal(state), state.facts)
  if (seerrUser.peek()) {
    // A person first liked in the library may have a Jellyfin portrait but no TMDB portrait yet.
    const missing = feedback(state.owner).choices.value.liked.filter((one) => one.kind === 'person' && /^\d+$/.test(one.key) && !one.picture && !state.portraits.has(one.key))
    const portraits = async () => {
      for (const { key } of missing) {
        if (!active(state) || !keepGoing()) return
        const info = await seerrGet<SeerrTitle>('/person/' + key).catch(() => null)
        if (info?.profilePath) state.portraits.set(key, info.profilePath)
      }
      if (missing.length && active(state) && keepGoing()) draw(personal(state), state.facts)
    }
    const viewer = { active: keepGoing, draw: () => draw(personal(state), state.facts) }
    state.viewers.add(viewer)
    try {
      await Promise.all([learn(state), portraits()])
      if (active(state) && keepGoing()) viewer.draw()
    } finally { state.viewers.delete(viewer) }
  }
}

/** Interleave what this person likes with recent viewing, and then all other kinds in a different order each day. */
export async function tastePlan(from: Client): Promise<Category[]> {
  const state = await prepare(from)
  if (!active(state)) return []
  const { liked, started } = profile(state), plan: Category[] = []
  const avoided = new Set(feedback(state.owner).choices.value.disliked.map(categoryId)), used = new Set(avoided)
  const add = (category?: Category) => {
    if (!category || used.has(categoryId(category))) return
    used.add(categoryId(category))
    plan.push(category)
  }
  const own = personal(state).map((one) => one.category).filter((one) => one.kind !== 'person')
  const seen = liked.filter(({ item, date }) => date && item.Name && started.has(keyOf(item)) && /^\/(?:movie|tv)\/\d+$/.test(keyOf(item))).slice(0, 9)
  while (own.length || seen.length) {
    add(own.shift()); add(own.shift())
    const item = seen.shift()?.item
    if (item) add({ kind: 'because', key: keyOf(item), name: 'Because you watched ' + item.Name })
  }
  const day = Math.floor(Date.now() / 86_400_000)
  function rotate<T>(all: T[]) { const start = day % all.length; return [...all.slice(start), ...all.slice(0, start)] }
  const subjects = rotate(Object.keys(themes).map((name): Category => ({ kind: 'theme', key: name, name })))
  const general = rotate(Object.keys(genres).map((name): Category => ({ kind: 'genre', key: name, name })))
  const years = Array.from({ length: 8 }, (_, index) => String(1950 + index * 10))
  const mixes = rotate(general.filter((one) => !avoided.has(categoryId(one)) && !['Kids', 'Reality', 'Documentaries', 'Music', 'Family'].includes(one.key)).flatMap((one) =>
    years.slice(1).filter((year) => !avoided.has('decade/' + year)).map((year): Category => ({ kind: 'mix', key: one.name + '/' + year, name: year + 's ' + one.name.toLowerCase() }))))
  const others = rotate<Category>([
    ...Object.entries(studios).map(([key, name]): Category => ({ kind: 'studio', key, name })),
    ...years.map((key): Category => ({ kind: 'decade', key, name: key + 's' })),
    ...['ja', 'ko', 'fr', 'hi', 'es', 'it', 'de', 'sv', 'da', 'zh'].map((key): Category => ({ kind: 'language', key, name: 'In ' + languageName(key) })),
  ])
  while (subjects.length || general.length || mixes.length || others.length) {
    add(subjects.shift()); add(general.shift()); add(subjects.shift()); add(mixes.shift()); add(subjects.shift()); add(others.shift())
  }
  return plan
}

export async function categoryLibrary(from: Client, category: Category): Promise<Item[]> {
  if (!isTaste(category) && category.kind !== 'mix' && category.kind !== 'because') return []
  const state = stateOf(from)
  await Promise.all([tasteCatalog(from).catch(() => []), state.saved])
  if (!active(state)) return []
  if (category.kind === 'because') {
    const item = state.items.find((one) => keyOf(one) === category.key)
    return item ? shelf(state).similar(item) : []
  }
  if (!state.groups) {
    state.groups = new Map()
    for (const item of state.items) {
      for (const part of categories(item, state.facts.get(keyOf(item)))) {
        const id = categoryId(part)
        if (!state.groups.has(id)) state.groups.set(id, [])
        state.groups.get(id)!.push(item)
      }
    }
  }
  if (category.kind === 'mix') {
    const [genre, year] = category.key.split('/'), decade = new Set(state.groups.get('decade/' + year))
    return (state.groups.get('genre/' + genre) ?? []).filter((item) => decade.has(item))
  }
  return state.groups.get(categoryId(category)) ?? []
}

async function readSource({ path, type, query }: Source) {
  const answer = await seerrGet<{ results?: SeerrTitle[]; cast?: SeerrTitle[]; crew?: SeerrTitle[] }>(path, query)
  const titles = answer.results ?? [...answer.cast ?? [], ...answer.crew ?? []]
  return titles.map((one) => listed(one, type)).filter((one): one is Item => !!one && one.Type !== 'Person')
}
async function firstAnswers(complete: Promise<unknown>) {
  let timer = 0
  try { await Promise.race([complete, new Promise<void>((done) => { timer = window.setTimeout(done, 1500) })]) }
  finally { clearTimeout(timer) }
}

/** Use a few recommendations and favourite categories beyond the general lists. Don't hold up Explore if a source is slow. */
async function additional(state: State, pool: Map<string, Item>) {
  const queries: (Source & { weight: number })[] = [], boost = new Map<string, number>()
  for (const { item, weight } of profile(state).liked) {
    const path = keyOf(item)
    if (!/^\/(movie|tv)\/\d+$/.test(path)) continue
    queries.push({ weight, path: path + '/recommendations', type: item.Type === 'Movie' ? 'movie' : 'tv' })
    if (queries.length === 2) break
  }
  for (const { category } of personal(state).slice(0, 2)) {
    const source = categorySources(category)[0]
    if (source) queries.push({ ...source, weight: 1 })
  }
  const jobs = queries.map(async (source) => {
    const titles = await readSource(source)
    titles.forEach((item, index) => {
      const key = keyOf(item)
      if (!pool.has(key)) pool.set(key, item)
      boost.set(key, (boost.get(key) ?? 0) + source.weight / Math.log2(2 + index / 4))
    })
  })
  await firstAnswers(Promise.allSettled(jobs))
  return boost
}

/** Generic lists don't say who made a film. Remember membership of the lists that do. */
const needsList = (category: Category) => ['person', 'studio', 'theme'].includes(category.kind)
export function collectCategory(from: Client, category: Category, items: Item[]) {
  if (!needsList(category) || !items.length) return
  const state = stateOf(from), id = categoryId(category)
  if (!active(state)) return
  if (!state.collected.has(id)) state.collected.set(id, new Set())
  const seen = state.collected.get(id)!
  for (const item of items) if (item.Type !== 'Person') seen.add(keyOf(item))
}

export function isAvoided(item: Item): boolean {
  tasteRevision.value
  const owner = client.value
  if (!owner) return false
  const { disliked } = feedback(owner).choices.value
  if (!disliked.length) return false
  const state = stateOf(owner), key = keyOf(item), own = categories(item, state.facts.get(key) ?? item.Seerr).map(categoryId)
  return disliked.some((one) => own.includes(categoryId(one)) || state.collected.get(categoryId(one))?.has(key))
}

async function collectDislikes(state: State) {
  if (state.collecting) return firstAnswers(state.collecting)
  const wanted = feedback(state.owner).choices.value.disliked.filter((one) => needsList(one) && !state.collected.has(categoryId(one)))
  const worker = async () => {
    while (wanted.length && active(state) && seerrUser.peek()) {
      const category = wanted.shift()!
      for (const source of categorySources(category)) {
        if (!active(state) || !seerrUser.peek()) return
        collectCategory(state.owner, category, await readSource(source).catch(() => []))
      }
    }
  }
  if (!wanted.length) return
  state.collecting = Promise.all([worker(), worker()]).then(() => {}).finally(() => { state.collecting = undefined })
  return firstAnswers(state.collecting)
}

export async function forYou(from: Client, items: Item[], includeMore = true): Promise<Item[]> {
  const state = await prepare(from)
  if (!active(state)) return []
  const pool = new Map(items.map((item) => [keyOf(item), item]))
  const [boost] = includeMore && seerrUser.peek() ? await Promise.all([additional(state, pool), collectDislikes(state)]) : []
  if (!active(state)) return []
  const prefs = feedback(state.owner), taken = new Set([...state.items.map(keyOf), ...state.taken, ...prefs.wishes.value.dismissed.map((key) => key.slice(4))])
  for (const one of prefs.choices.value.disliked) for (const key of state.collected.get(categoryId(one)) ?? []) taken.add(key)
  return rankSeerr([...pool.values()], profile(state).liked, state.facts, prefs.choices.value, taken, Date.now(), boost)
}
