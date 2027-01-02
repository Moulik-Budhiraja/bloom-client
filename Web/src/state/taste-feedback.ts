// The Mac stores votes separately from its list of dismissed suggestions and Seerr addresses.
import { signal } from '@preact/signals'
import type { Client } from '../api/client'
import type { Item } from '../api/types'
import { client } from './accounts'
import { show } from './app'
import { categoryId, isTaste, type Category } from './categories'
import { read, write } from './storage'
import type { Choices } from './tasteRanking.js'

export const tasteRevision = signal(0)
const changed = () => { tasteRevision.value = tasteRevision.peek() + 1 }
const same = (a: unknown, b: unknown) => JSON.stringify(a) === JSON.stringify(b)

interface Vote { category: Category; likes: boolean | null }
interface Wishes { dismissed: string[] }
interface Dismissal { id: string; remove: boolean }
const valid = (one: Category) => one && typeof one.name === 'string' && typeof one.key === 'string' && typeof one.kind === 'string'
const choicesOf = (value?: Choices): Choices => ({
  ...value,
  liked: Array.isArray(value?.liked) ? value.liked.filter(valid) : [],
  disliked: Array.isArray(value?.disliked) ? value.disliked.filter(valid) : [],
})
const wishesOf = (value?: Wishes): Wishes => ({ ...value, dismissed: Array.isArray(value?.dismissed) ? value.dismissed.filter((id) => typeof id === 'string') : [] })
function applyVote(value: Choices, { category, likes }: Vote): Choices {
  const next = { ...value }
  for (const name of ['liked', 'disliked'] as const) {
    const rest = value[name].filter((one) => categoryId(category) !== categoryId(one))
    next[name] = likes === (name === 'liked') ? [category, ...rest].slice(0, 100) : rest
  }
  return next
}
function applyDismissal(value: Wishes, { id, remove }: Dismissal): Wishes {
  const rest = value.dismissed.filter((one) => one !== id)
  return { ...value, dismissed: remove ? rest : [id, ...rest].slice(0, 400) }
}

/** Replay just the local edits over what the other devices left, including edits made while the server was away. */
function shelf<T, Edit>(from: Client, name: string, clean: (value?: T) => T, apply: (value: T, edit: Edit) => T) {
  const key = `remembered/${from.accountKey}/${name}`, saved = read<{ value: T; pending: Edit[] }>(key)
  let value = clean(saved?.value), pending = saved?.pending ?? [], syncing: Promise<void> | undefined, last = 0
  const keep = (next: T) => {
    if (!same(next, value)) { value = next; changed() }
    write(key, { value, pending })
  }
  function refresh(force = false): Promise<void> {
    if (syncing) return syncing
    if (!force && !pending.length && Date.now() - last < 60_000) return Promise.resolve()
    return syncing = Promise.resolve().then(async () => {
      do {
        if (client.peek() !== from) return
        const edits = pending.slice(), data = await from.preferences(name)
        if (client.peek() !== from) return
        const original = clean(JSON.parse(data.CustomPrefs?.bloom || 'null')), next = edits.reduce(apply, original)
        if (!same(original, next)) await from.savePreferences({ Client: 'Bloom', CustomPrefs: { bloom: JSON.stringify(next) } }, name)
        if (client.peek() !== from) return
        pending = pending.slice(edits.length)
        keep(pending.reduce(apply, next))
        last = Date.now()
      } while (pending.length)
    }).catch(() => { /* A malformed or unavailable copy is left alone until the next refresh. */ }).finally(() => { syncing = undefined })
  }
  return {
    get value() { return value },
    change(edit: Edit) {
      if (client.peek() !== from) return
      pending.push(edit)
      keep(apply(value, edit))
      return refresh()
    },
    refresh,
  }
}

function make(from: Client) {
  return { choices: shelf(from, 'bloomtaste', choicesOf, applyVote), wishes: shelf(from, 'bloomrequests', wishesOf, applyDismissal) }
}
const states = new WeakMap<Client, ReturnType<typeof make>>()
export function feedback(from: Client) {
  if (!states.has(from)) states.set(from, make(from))
  return states.get(from)!
}

export async function refreshTaste(force = true) {
  const from = client.peek()
  if (!from) return
  const { choices, wishes } = feedback(from)
  await Promise.all([choices.refresh(force), wishes.refresh(force)])
}
export function choices() {
  tasteRevision.value
  return client.value ? feedback(client.value).choices.value : choicesOf()
}
export function likes(category: Category): boolean | null {
  const match = (other: Category) => categoryId(category) === categoryId(other), { liked, disliked } = choices()
  return liked.some(match) ? true : disliked.some(match) ? false : null
}

export function vote(category: Category, like: boolean | null) {
  const from = client.peek(), before = likes(category)
  if (!from || !isTaste(category) || before === like) return
  const { choices } = feedback(from)
  const job = choices.change({ category, likes: like })
  if (like === false) show(`You'll see less of ${category.name}`, [{ title: 'Undo', run: () => { choices.change({ category, likes: before }) } }], 6)
  return job
}
export function isDismissed(item: Item) {
  tasteRevision.value
  return !!client.value && feedback(client.value).wishes.value.dismissed.includes(item.Id)
}
export function dismiss(item: Item) {
  const from = client.peek()
  if (!from || !/^tmdb\/(movie|tv)\/\d+$/.test(item.Id)) return
  const { wishes } = feedback(from)
  const job = wishes.change({ id: item.Id, remove: false })
  show(`You won't be recommended ${item.Name ?? 'this title'} again`, [{ title: 'Undo', run: () => { wishes.change({ id: item.Id, remove: true }) } }], 6)
  return job
}
