// What's kept on the TV between launches. A copy in memory answers at once.
const memory = new Map()

/** Jellyfin user ids are unique within a server. Old entries without server ids used just the user. */
export const accountKey = (account) => !account ? '' : account.server ? account.server + '/' + account.user : account.user

export function read(key) {
  if (memory.has(key)) return memory.get(key)
  let value
  try { value = JSON.parse(localStorage.getItem(key)) } catch (e) { value = null }
  memory.set(key, value)
  return value
}

/** `text` is for a value that has been turned into text already. */
export function write(key, value, text = JSON.stringify(value)) {
  try { localStorage.setItem(key, text) } catch (e) {
    // Full. Copies of pages can all be fetched again.
    forgetPages()
    try { localStorage.setItem(key, text) } catch (e2) {
      // Account changes must either survive restart or report failure.
      if (key !== 'accounts' && !key.startsWith('credential ')) memory.set(key, value)
      return false
    }
  }
  memory.set(key, value)
  return true
}

export function remove(key) {
  // An unavailable storage API mustn't expose a deleted sign-in again in this session.
  memory.set(key, null)
  try { localStorage.removeItem(key); return true } catch (e) { return false }
}

function pageKeys(owner) {
  const keys = new Set(Object.keys(localStorage).concat(Array.from(memory.keys())))
  return Array.from(keys).filter((key) => key.startsWith('page ') && (!owner || key.endsWith(' ' + owner)))
}

export function forgetPages(owner) {
  for (const key of pageKeys(owner)) remove(key)
}

export function movePages(previous, next) {
  for (const key of pageKeys(previous)) {
    const value = read(key)
    if (value != null && write(key.slice(0, -previous.length) + next, value)) remove(key)
  }
}
