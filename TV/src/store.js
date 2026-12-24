// What's kept on the TV between launches. A copy in memory answers at once.
const memory = new Map()

export function read(key) {
  if (memory.has(key)) return memory.get(key)
  let value
  try { value = JSON.parse(localStorage.getItem(key)) } catch (e) { value = null }
  memory.set(key, value)
  return value
}

/** `text` is for a value that has been turned into text already. */
export function write(key, value, text = JSON.stringify(value)) {
  memory.set(key, value)
  try { localStorage.setItem(key, text) } catch (e) {
    // Full. Copies of pages can all be fetched again.
    forgetPages()
    try { localStorage.setItem(key, text) } catch (e2) { /* It stays in memory. */ }
  }
}

export function remove(key) {
  memory.delete(key)
  localStorage.removeItem(key)
}

export function forgetPages() {
  for (const key of Object.keys(localStorage)) if (key.startsWith('page ')) localStorage.removeItem(key)
}

const usual = { subtitles: 'default', subtitleLanguage: '', audioLanguage: '', subtitleSize: 1, posters: 1, next: true, intros: 'ask', bitrate: 0 }
export const prefs = Object.assign({}, usual, read('prefs'))
export function setPref(key, value) {
  prefs[key] = value
  write('prefs', prefs)
}
