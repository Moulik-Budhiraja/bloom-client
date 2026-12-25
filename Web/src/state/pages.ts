import { signal, type Signal } from '@preact/signals'
import { createContext } from 'preact'
import { useContext, useEffect, useMemo } from 'preact/hooks'
import type { Client } from '../api/client'
import { client, current } from './accounts'
import { pageTitle } from './router'
import { disk } from './storage'

/** Goes up when the library or someone's progress changes, so open pages fetch what they show again. */
export const revision = signal(0)
/** Goes up when the connection was gone and is back. What couldn't be loaded in the meantime is worth another try. */
export const returns = signal(0)

/** What pages were last seen to hold, so that one opened again is complete in its first frame. */
export const store = {
  entries: new Map<string, { value: unknown; date: number }>(),
  get<T>(key: string) { return this.entries.get(key)?.value as T | undefined },
  set(key: string, value: unknown, date = Date.now()) {
    // The one that was used last goes to the end.
    this.entries.delete(key)
    this.entries.set(key, { value, date })
    if (this.entries.size > 160) for (const old of [...this.entries.keys()].slice(0, 40)) this.entries.delete(old)
  },
  age(key: string) { return (Date.now() - (this.entries.get(key)?.date ?? 0)) / 1000 },
  /** Something changed on the server, so everything is fetched again when it's next opened. Until that's in, the last copy still shows. */
  expire() { for (const entry of this.entries.values()) entry.date = 0 },
  clear() { this.entries.clear() },
}

/** Whether a page is the one in front, with nothing over it. */
export const PageContext = createContext<{ isActive: Signal<boolean> }>({ isActive: signal(true) })
export const useIsActive = () => useContext(PageContext).isActive.value

/** Names the page in the browser's tab and its history. */
export function usePageTitle(name: string | undefined) {
  const isActive = useIsActive()
  useEffect(() => { if (isActive && name) pageTitle.value = name }, [isActive, name])
}

export interface Request<T> { key: string; fetch: (client: Client, signal: AbortSignal) => Promise<T> }
export interface Loaded<T> {
  value: T | undefined
  failure: string | null
  edit: (change: (value: T) => T) => void
}
interface LoadOptions {
  /** How many seconds old a copy may be for it not to be fetched again. */
  age?: number
  /** Keeps the copy that's shown, and the fresh one is for the next time. It's for lists the server makes up anew each time. */
  stays?: boolean
  /** Fetches again every so many seconds. */
  every?: number
  /** What the answer depends on besides its key. When this changes, the copy that's shown is out of date. */
  depends?: string
  /** Shows the last copy, but asks for nothing yet. */
  waits?: boolean
}
const dependedOn = new Map<string, string>()

export const keyFor = (key: string) => `${current.value?.userId ?? ''}/${key}`

/** Something a page shows: the last copy at once, then a fresh one. It's fetched again whenever the server says that something changed. */
export function useLoaded<T>(request: Request<T> | null, { age = 60, stays = false, every, depends = '', waits = false }: LoadOptions = {}): Loaded<T> {
  const key = request ? keyFor(request.key) : ''
  const state = useMemo(() => ({ value: signal(key ? store.get<T>(key) : undefined), failure: signal<string | null>(null) }), [key])
  const isActive = useIsActive(), now = revision.value, owner = client.value

  useEffect(() => {
    if (!request || !owner || !isActive) return
    const stop = new AbortController()
    let timer = 0
    const load = async (most: number) => {
      if (state.value.value === undefined) {
        const saved = await disk.read<T>(key)
        if (stop.signal.aborted) return
        if (saved !== undefined && state.value.value === undefined) { state.value.value = saved; store.set(key, saved, 0) }
      }
      if (waits) return
      const isOther = (dependedOn.get(key) ?? depends) !== depends
      if (state.value.value === undefined || isOther || store.age(key) >= most) {
        try {
          const fresh = await request.fetch(owner, stop.signal)
          if (stop.signal.aborted) return
          state.failure.value = null
          dependedOn.set(key, depends)
          const text = JSON.stringify(fresh)
          if (text !== JSON.stringify(state.value.value) && !(stays && state.value.value !== undefined)) state.value.value = fresh
          store.set(key, fresh)
          disk.write(key, fresh)
        } catch (error) {
          if (stop.signal.aborted) return
          state.failure.value = error instanceof Error ? error.message : String(error)
        }
      }
      if (every && !stop.signal.aborted) timer = window.setTimeout(() => load(0), every * 1000)
    }
    load(age)
    return () => { stop.abort(); clearTimeout(timer) }
  }, [key, now, isActive, owner, every, depends, waits])

  return {
    value: state.value.value,
    failure: state.failure.value,
    edit: (change) => {
      if (state.value.value === undefined) return
      state.value.value = change(state.value.value)
      store.set(key, state.value.value, 0)
    },
  }
}

const ahead = new Set<string>()
/** Has a page's copy ready before it's opened. */
export async function fetchAhead<T>(request: Request<T>, owner: Client, age = 60) {
  const key = keyFor(request.key)
  if (ahead.has(key) || (store.get(key) !== undefined && store.age(key) < age)) return
  ahead.add(key)
  try { const value = await request.fetch(owner, new AbortController().signal); if (client.value === owner) store.set(key, value) } catch { /* The page asks again by itself. */ }
  ahead.delete(key)
}
