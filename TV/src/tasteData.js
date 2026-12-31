// Taste belongs to a Jellyfin account, including edits made while its server was away.
import { app, changed } from './app.js'
import { accountKey, read, write } from './store.js'
import { trim } from './api.js'
import { categoryId } from './tasteCategories.js'
import { keyOf, Shelf, viewing } from './tasteRanking.js'

const states = new WeakMap()
const scope = '/DisplayPreferences/bloomtaste'
const valid = (category) => category && typeof category.name === 'string' && typeof category.key === 'string' && typeof category.kind === 'string'
function choicesOf(value) {
  const choices = Object.assign({ liked: [], disliked: [] }, value)
  for (const name of ['liked', 'disliked']) choices[name] = Array.isArray(choices[name]) ? choices[name].filter(valid) : []
  return choices
}
export function currentTaste() {
  const { client, account } = app
  if (!states.has(client)) {
    const key = 'taste ' + accountKey(account), kept = read(key) || {}
    states.set(client, {
      client, key, choices: choicesOf(kept.choices), pending: kept.pending || [], requested: new Map(), facts: new Map(), items: [], history: [],
    })
  }
  return states.get(client)
}

function edit(choices, { category, likes }) {
  const next = Object.assign({}, choices)
  for (const name of ['liked', 'disliked']) {
    const rest = choices[name].filter((x) => categoryId(x) !== categoryId(category))
    next[name] = likes === (name === 'liked') ? [category].concat(rest).slice(0, 100) : rest
  }
  return next
}
const save = ({ key, choices, pending }) => write(key, { choices, pending })

/** Read before writing, and reapply only the changes to this account, including ones made while the request was in flight. */
export function refreshTaste(state, force = false) {
  if (state.syncing) return state.syncing
  if (!force && Date.now() - state.refreshed < 60000 && !state.pending.length) return Promise.resolve()
  const { client } = state, query = { userId: client.user, client: 'Bloom' }
  state.syncing = Promise.resolve().then(async () => {
    do {
      const pending = state.pending.slice(), answer = await client.get(scope, query)
      if (app.client !== client) return
      const text = answer.CustomPrefs && answer.CustomPrefs.bloom, theirs = choicesOf(text ? JSON.parse(text) : null), next = pending.reduce(edit, theirs)
      if (JSON.stringify(theirs) !== JSON.stringify(next)) await client.post(scope, { Client: 'Bloom', CustomPrefs: { bloom: JSON.stringify(next) } }, query)
      if (app.client !== client) return
      state.pending = state.pending.slice(pending.length)
      state.choices = state.pending.reduce(edit, next)
      save(state)
      state.refreshed = Date.now()
    } while (state.pending.length)
  }).catch(() => { /* An edit stays on this TV until we can read and save the account's copy. */ }).then(() => { state.syncing = null })
  return state.syncing
}
export function say(state, category, likes) {
  if (app.client !== state.client) return
  const change = { category, likes }
  state.choices = edit(state.choices, change)
  state.pending.push(change)
  save(state)
  changed()
  return refreshTaste(state)
}

// Share one library between Search, Explore and Your taste. A title prefetch alone mustn't trigger a library download.
export async function tasteCatalog() {
  const state = currentTaste(), { client } = state
  if (Date.now() - state.loaded < 60000) return state.items
  if (state.loading) return state.loading
  const shared = { userId: client.user, recursive: true, enableTotalRecordCount: false, excludeLocationTypes: 'Virtual', collapseBoxSetItems: false }
  const library = client.get('/Items', Object.assign({}, shared, { includeItemTypes: 'Movie,Series', sortBy: 'SortName', fields: 'PrimaryImageAspectRatio,OriginalTitle,ProviderIds,Genres,Tags,Studios,RecursiveItemCount', enableImageTypes: 'Primary,Backdrop,Thumb,Logo', imageTypeLimit: 1 }))
  const history = client.get('/Items', Object.assign({}, shared, { includeItemTypes: 'Movie,Episode', isPlayed: true, limit: 300, sortBy: 'DatePlayed', sortOrder: 'Descending', enableImages: false })).catch(() => null)
  const loading = state.loading = Promise.all([library, history, refreshTaste(state)]).then(([all, seen]) => {
    if (client !== app.client) throw Error('The account changed.')
    // A title may have been watched or marked while this list was on the way.
    if (state.loading !== loading) return state.loading || state.items
    state.items = all.Items.filter((x) => ['Movie', 'Series'].includes(x.Type))
    if (seen) state.history = seen.Items || []
    state.shelf = null
    state.loaded = Date.now()
    return state.items
  })
  try { return await loading } finally { if (state.loading === loading) state.loading = null }
}

export function tasteRequests(requests) {
  if (!app.client) return
  const state = currentTaste()
  state.requested.clear()
  for (const request of requests) {
    const media = request.media || {}, type = request.type || media.mediaType
    if (!['movie', 'tv'].includes(type) || !(Number(media.tmdbId) > 0)) continue
    const key = '/' + type + '/' + Number(media.tmdbId)
    state.requested.set(key, Math.max(state.requested.get(key) || 0, Date.parse(request.createdAt) || 0))
  }
}

export function profile({ items, history, requested }) {
  const keys = new Set(items.map(keyOf)), all = items.slice()
  requested.forEach((date, key) => { if (!keys.has(key)) all.push({ Id: key, Type: key.startsWith('/tv/') ? 'Series' : 'Movie' }) })
  return viewing(all, history, requested)
}
const shelfOf = (state) => state.shelf || (state.shelf = new Shelf(state.items))
export async function tasteSuggestions() {
  const state = currentTaste(), { client } = state
  try { await tasteCatalog() } catch (e) { if (app.client !== client) return [] }
  if (!state.items.length) return client.suggestions()
  const items = await shelfOf(state).suggestions(profile(state), state.choices, state.facts)
  return client === app.client ? items.map(trim) : []
}
export async function tasteSimilar(item) {
  if (!app.client.get) return app.client.similar(item.Id)
  const state = currentTaste()
  const matches = state.items.length ? shelfOf(state).similar(item) : []
  if (matches.length) return matches.map(trim)
  return state.client.similar(item.Id)
}

export function invalidateTaste() {
  const state = states.get(app.client)
  if (state) { state.loaded = 0; state.loading = null }
}
