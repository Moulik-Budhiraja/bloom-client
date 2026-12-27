// Bloom keeps the exact value another device chose, even where the TV has fewer choices.
import { read, remove, write } from './store.js'
import { LANGUAGES } from './text.js'

const usual = { subtitles: 'default', subtitleLanguage: '', audioLanguage: '', subtitleSize: 1, posters: 1, next: true, intros: 'ask', bitrate: 0 }
const keys = Object.keys(usual)
const names = { next: 'playNext', intros: 'segmentActions.Intro', bitrate: 'homeBitrate', subtitleSize: 'subtitleSize', posters: 'cardSize' }
const nameOf = (key) => names[key] || `tv.${key}`
const sizes = { subtitleSize: [80, 100, 130, 150], posters: [80, 100, 120] }
const intros = { ask: 'ask', always: 'skip', never: 'ignore' }

function encode(key, value, updated) {
  if (sizes[key]) value = sizes[key][value]
  if (key === 'intros') value = intros[value]
  if (key === 'bitrate') value *= 1000000
  return { value: JSON.stringify(value), updated }
}

function decode(key, entry) {
  if (!entry || !Number.isSafeInteger(entry.updated) || entry.updated < 0 || typeof entry.value !== 'string') return
  let value
  try { value = JSON.parse(entry.value) } catch (e) { return }
  if (sizes[key]) {
    const [min, max] = key === 'posters' ? [60, 180] : [30, 300]
    if (typeof value === 'number' && value >= min && value <= max) return sizes[key].reduce((best, size, i, list) => Math.abs(size - value) < Math.abs(list[best] - value) ? i : best, 0)
  } else if (key === 'intros') return Object.keys(intros).find((k) => intros[k] === value)
  else if (key === 'bitrate') {
    if (Number.isSafeInteger(value) && value >= 0 && value <= 120000000) return value / 1000000
  } else if (key === 'next') { if (typeof value === 'boolean') return value }
  else if (key === 'subtitles') { if (['default', 'off', 'always'].includes(value)) return value }
  else if (LANGUAGES.some(([code]) => code === value)) return value
}

/** Another device's cap may be between the TV's usual choices. */
export function ratesIncluding(rate, rates = [40, 20, 10, 5]) {
  if (rate && !rates.includes(rate)) rates = rates.concat(rate).sort((a, b) => b - a)
  return [[0, 'Original']].concat(rates.map((value) => [value, `${value} Mbps`]))
}

export const prefs = Object.assign({}, usual)
let active = null
export const isLocal = (key) => !!active && active.local[key] != null

function apply() {
  const changed = []
  for (const key of keys) {
    const shared = active && decode(key, active.shared[nameOf(key)])
    const next = isLocal(key) ? active.local[key] : shared == null ? usual[key] : shared
    if (next !== prefs[key]) { prefs[key] = next; changed.push(key) }
  }
  if (changed.length && active && active.notify) active.notify(changed)
}

function keep() {
  write(active.id, { shared: active.shared, local: active.local })
  apply()
}

/** Keep the current value here, or go back to following the account. */
export function setLocal(key, local) {
  if (!active || local === isLocal(key)) return
  if (local) active.local[key] = prefs[key]
  else delete active.local[key]
  keep()
  if (!local) refreshPreferences()
}

export function setPref(key, value) {
  if (!active || prefs[key] === value) return
  if (isLocal(key)) active.local[key] = value
  else {
    const name = nameOf(key), previous = active.shared[name]
    active.shared[name] = encode(key, value, Math.max(Date.now(), previous ? previous.updated + 1 : 0))
    active.edited = true
  }
  keep()
  if (!isLocal(key)) refreshPreferences()
}

export function usePreferences(account, client, notify) {
  if (!account) { active = null; apply(); return }
  const id = `settings ${account.server || account.base}/${account.user}`
  const { shared = {}, local = {} } = read(id) || {}
  active = { id, client, shared, local }
  // Only the first account on this TV inherits its old choices. Anything already on the server wins.
  const old = read('prefs')
  if (old) {
    for (const key of keys) {
      const name = nameOf(key)
      if (shared[name] || old[key] == null || old[key] === usual[key]) continue
      const entry = encode(key, old[key], 0)
      if (decode(key, entry) === old[key]) shared[name] = entry
    }
    keep()
    remove('prefs')
  } else apply()
  active.notify = notify
  return refreshPreferences()
}

// The cached timestamps also cover edits made offline, even if the TV was switched off before the next try.
export function refreshPreferences() {
  if (!active) return Promise.resolve()
  if (!active.sending) active.sending = exchange(active)
  return active.sending
}

async function exchange(owner) {
  await null
  try {
    do {
      const theirs = await owner.client.settings()
      if (active !== owner || !theirs || typeof theirs !== 'object' || Array.isArray(theirs)) return
      let send = false, received = false
      for (const key of keys) {
        const name = nameOf(key), mine = owner.shared[name], other = theirs[name]
        const valid = decode(key, other) != null
        if (mine && (!valid || mine.updated > other.updated)) { theirs[name] = mine; send = true }
        else if (valid && (!mine || mine.updated !== other.updated || mine.value !== other.value)) { owner.shared[name] = other; received = true }
      }
      owner.edited = false
      if (received) keep()
      if (send) await owner.client.saveSettings(theirs)
    } while (active === owner && owner.edited)
  } catch (e) { /* Retry on the next change, reconnect or visit. */ }
  finally { owner.sending = null }
}
