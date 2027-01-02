// What's kept in this browser: small things at once in localStorage, and whole pages in IndexedDB.
import { idle } from './idle'

/** A browser that has no room, or was told to keep nothing, throws when it's asked to. What it doesn't take lasts until the page is closed. */
function box(name: 'localStorage' | 'sessionStorage') {
  const memory = new Map<string, string>()
  const real = <T>(use: (storage: Storage) => T): T | undefined => { try { return use(globalThis[name]) } catch { return undefined } }
  return {
    get: (key: string): string | null => memory.get(key) ?? real((storage) => storage.getItem(key)) ?? null,
    set(key: string, value: string) { memory.delete(key); if (!real((storage) => { storage.setItem(key, value); return true })) memory.set(key, value) },
    remove(key: string) { memory.delete(key); real((storage) => storage.removeItem(key)) },
    keys: () => [...memory.keys(), ...real((storage) => Object.keys(storage)) ?? []],
  }
}
/** Shared by all tabs, and there again on the next visit. */
export const local = box('localStorage')
/** This tab's own, also after reloading it. */
export const session = box('sessionStorage')

const PREFIX = 'bloom.'
export function read<T>(key: string): T | null {
  try { return JSON.parse(local.get(PREFIX + key) ?? 'null') } catch { return null }
}
export function write(key: string, value: unknown) { if (value == null) local.remove(PREFIX + key); else local.set(PREFIX + key, JSON.stringify(value)) }
export function forgetAll(start: string) { for (const key of local.keys()) if (key.startsWith(PREFIX + start)) local.remove(key) }

let opening: Promise<IDBDatabase> | null = null
const open = () => (opening ??= new Promise((resolve, reject) => {
  const request = indexedDB.open('bloom', 1)
  request.onupgradeneeded = () => { request.result.createObjectStore('pages').createIndex('used', 'used') }
  request.onsuccess = () => resolve(request.result)
  request.onerror = request.onblocked = () => reject(request.error)
}))
const done = <T>(request: IDBRequest<T>) => new Promise<T>((resolve, reject) => { request.onsuccess = () => resolve(request.result); request.onerror = () => reject(request.error) })

/** Pages that are still to be put away. Copying a big one takes a moment that whatever is just appearing needs more. */
const waiting = new Map<string, { value: unknown; used: number }>()
let isWaiting = false
function putAway() {
  if (isWaiting || !waiting.size) return
  isWaiting = true
  idle(async () => {
    const [key, page] = waiting.entries().next().value ?? []
    // It counts as waiting until the store is open, because whoever it belongs to may sign out by then.
    try { const base = await open(); if (key && waiting.get(key) === page) await done(base.transaction('pages', 'readwrite').objectStore('pages').put(page, key)) } catch { /* Then it's fetched again. */ }
    if (key && waiting.get(key) === page) waiting.delete(key)
    isWaiting = false
    putAway()
  }, 1500)
}

/** The last copy of each page, so that one opened again has something to show at once. It does nothing where a browser keeps nothing. */
export const disk = {
  async read<T>(key: string): Promise<T | undefined> {
    if (waiting.has(key)) return waiting.get(key)!.value as T
    try { return (await done((await open()).transaction('pages').objectStore('pages').get(key)))?.value } catch { return undefined }
  },
  write(key: string, value: unknown) { waiting.set(key, { value, used: Date.now() }); putAway() },
  async remove(key: string) {
    waiting.delete(key)
    try { await done((await open()).transaction('pages', 'readwrite').objectStore('pages').delete(key)) } catch { /* Storage isn't available. */ }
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
    for (const key of [...waiting.keys()]) if (key.startsWith(owner + '/')) waiting.delete(key)
    try {
      const store = (await open()).transaction('pages', 'readwrite').objectStore('pages')
      for (const key of await done(store.getAllKeys())) if (String(key).startsWith(owner + '/')) store.delete(key)
    } catch { /* There's nothing to take away. */ }
  },
}
