import { signal, type Signal } from '@preact/signals'
import { createContext } from 'preact'
import { useContext, useEffect, useMemo } from 'preact/hooks'
import type { Client } from '../api/client'
import { accountKey, client, current } from './accounts'
import { pageTitle } from './router'
import { disk } from './storage'

/** Goes up when the library or someone's progress changes, so open pages fetch what they show again. */
export const revision = signal(0)
/** Goes up when the connection was gone and is back. What couldn't be loaded in the meantime is worth another try. */
export const returns = signal(0)

/** Pages about one thing come by the hundreds when they're fetched ahead, and mustn't push out the few that everything starts from. */
const isOne = (key: string) => /^[^/]*\/(title|person|set|album|artist|ratings|imdb|work|request|related|recent|parts|known)\//.test(key)
/** What pages were last seen to hold, so that one opened again is complete in its first frame. */
export const store = {
  entries: new Map<string, { value: unknown; date: number }>(),
  get<T>(key: string) {
    const entry = this.entries.get(key)
    // The one that was used last goes to the end.
    if (entry) { this.entries.delete(key); this.entries.set(key, entry) }
    return entry?.value as T | undefined
  },
  set(key: string, value: unknown, date = Date.now()) {
    this.entries.delete(key)
    this.entries.set(key, { value, date })
    const most = isOne(key) ? 160 : 60, alike = [...this.entries.keys()].filter((one) => isOne(one) === isOne(key))
    if (alike.length > most) for (const old of alike.slice(0, most / 4)) this.entries.delete(old)
  },
  age(key: string) { return (Date.now() - (this.entries.get(key)?.date ?? 0)) / 1000 },
  /** Something changed on the server, so everything is fetched again when it's next opened. Until that's in, the last copy still shows. */
  expire() { this.changes++; for (const entry of this.entries.values()) entry.date = 0 },
  /** How often that happened. An answer to something that was asked before the last time may already be out of date. */
  changes: 0,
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
/** How many pages are open and have nothing to show yet. What's fetched ahead of time waits for them. */
export const pressing = signal(0)
const dependedOn = new Map<string, string>()
interface Job { value: Promise<unknown>; /** What the store counted when it was asked for. */ changes: number; /** Someone waits for it now. */ hurry: () => void }
/** What's being fetched ahead of time. A page that opens in the meantime waits for that. */
const running = new Map<string, Job>()
/** An answer that's out of date is no use to anyone who asks now. */
const jobFor = (key: string) => { const job = running.get(key); return job?.changes === store.changes ? job : undefined }
/** The same server, asked for two things at a time. With more it's no sooner done with them, and everything on the screen waits meanwhile. */
function gently(owner: Client): { from: Client; hurry: () => void } {
  let free = 2
  const waiting: (() => void)[] = []
  const send = async (...asked: Parameters<Client['send']>) => {
    if (free > 0) free--
    else await new Promise<void>((resolve) => { waiting.push(resolve) })
    try { return await owner.send(...asked) } finally { const next = waiting.shift(); if (next) next(); else free++ }
  }
  return { from: Object.create(owner, { send: { value: send } }), hurry: () => { free = Infinity; for (const next of waiting.splice(0)) next() } }
}

export const keyFor = (key: string) => `${accountKey(current.value)}/${key}`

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
        const isPressing = state.value.value === undefined
        if (isPressing) pressing.value++
        try {
          const job = jobFor(key), { changes } = store
          job?.hurry()
          const fresh = await (job?.value.catch(() => undefined) as Promise<T | undefined> | undefined) ?? await request.fetch(owner, stop.signal)
          if (stop.signal.aborted) return
          state.failure.value = null
          dependedOn.set(key, depends)
          const text = JSON.stringify(fresh)
          if (text !== JSON.stringify(state.value.value) && !(stays && state.value.value !== undefined)) state.value.value = fresh
          store.set(key, fresh, changes === store.changes ? undefined : 0)
          disk.write(key, fresh)
        } catch (error) {
          if (stop.signal.aborted) return
          state.failure.value = error instanceof Error ? error.message : String(error)
        } finally { if (isPressing) pressing.value-- }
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

/** Has a page's copy ready before it's opened. Answers whether there's one now. One that's next is about to be opened. */
export async function fetchAhead<T>(request: Request<T>, owner: Client, age = 60, isNext = false): Promise<boolean> {
  const key = keyFor(request.key), known = jobFor(key), { changes } = store
  if (store.get(key) !== undefined && store.age(key) < age) return true
  if (known) { if (isNext) known.hurry(); return known.value.then(() => true, () => false) }
  const { from, hurry } = gently(owner)
  if (isNext) hurry()
  const job: Job = { value: request.fetch(from, new AbortController().signal), changes, hurry }
  running.set(key, job)
  try {
    const value = await job.value, isFresh = changes === store.changes
    if (client.value === owner && (isFresh || store.get(key) === undefined)) { store.set(key, value, isFresh ? undefined : 0); disk.write(key, value) }
  } catch { /* The page asks again by itself. */ }
  if (running.get(key) === job) running.delete(key)
  return store.get(key) !== undefined
}
/** Has any copy of a page here. An old one will do, because pages get a new one when they open. */
export async function have<T>(request: Request<T>, owner: Client, isNext = false): Promise<boolean> {
  const key = keyFor(request.key)
  if (store.get(key) !== undefined) return true
  const saved = await disk.read<T>(key)
  if (client.value !== owner) return false
  if (saved === undefined) return fetchAhead(request, owner, undefined, isNext)
  if (store.get(key) === undefined) store.set(key, saved, 0)
  return true
}
