// What's kept in this browser: small things at once in localStorage, and whole pages in IndexedDB.

const PREFIX = 'bloom.'
export function read<T>(key: string): T | null {
  try { return JSON.parse(localStorage.getItem(PREFIX + key) ?? 'null') } catch { return null }
}
export function write(key: string, value: unknown) {
  try {
    if (value == null) localStorage.removeItem(PREFIX + key); else localStorage.setItem(PREFIX + key, JSON.stringify(value))
  } catch { /* The browser has no room for it, or keeps nothing in a private window. */ }
}
export function forgetAll(start: string) {
  for (const key of Object.keys(localStorage)) if (key.startsWith(PREFIX + start)) localStorage.removeItem(key)
}

let opening: Promise<IDBDatabase> | null = null
const open = () => (opening ??= new Promise((resolve, reject) => {
  const request = indexedDB.open('bloom', 1)
  request.onupgradeneeded = () => { request.result.createObjectStore('pages').createIndex('used', 'used') }
  request.onsuccess = () => resolve(request.result)
  request.onerror = request.onblocked = () => reject(request.error)
}))
const done = <T>(request: IDBRequest<T>) => new Promise<T>((resolve, reject) => { request.onsuccess = () => resolve(request.result); request.onerror = () => reject(request.error) })

/** The last copy of each page, so that one opened again has something to show at once. It does nothing where a browser keeps nothing. */
export const disk = {
  async read<T>(key: string): Promise<T | undefined> {
    try { return (await done((await open()).transaction('pages').objectStore('pages').get(key)))?.value } catch { return undefined }
  },
  async write(key: string, value: unknown) {
    try { await done((await open()).transaction('pages', 'readwrite').objectStore('pages').put({ value, used: Date.now() }, key)) } catch { /* Then it's fetched again. */ }
  },
  /** Leaves the copies that were used last. */
  async tidy(most = 400) {
    try {
      const store = (await open()).transaction('pages', 'readwrite').objectStore('pages'), keys = await done(store.index('used').getAllKeys())
      for (const key of keys.slice(0, Math.max(0, keys.length - most))) store.delete(key)
    } catch { /* There's nothing to tidy. */ }
  },
  /** Takes away everything about one person. */
  async forget(owner: string) {
    try {
      const store = (await open()).transaction('pages', 'readwrite').objectStore('pages')
      for (const key of await done(store.getAllKeys())) if (String(key).includes(owner)) store.delete(key)
    } catch { /* There's nothing to take away. */ }
  },
}
