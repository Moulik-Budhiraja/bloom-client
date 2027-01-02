// What Bloom keeps with the account on the server, so that it's the same here, on the Mac, the phone and the TV: what was opened from search, and episodes taken out of Next up.
import { signal } from '@preact/signals'
import type { Item } from '../api/types'
import { accountKey, client, current } from './accounts'
import { read, write } from './storage'

export interface Recent { words?: string; item?: string; type?: string; name?: string }
interface Memory { recent: Recent[]; hidden: { item: string; show?: string }[] }
type Edit = (memory: Memory) => Memory

const MOST_RECENT = 12, MOST_HIDDEN = 200
const tidy = (kept: Partial<Memory> | null): Memory => ({ recent: kept?.recent ?? [], hidden: kept?.hidden ?? [] })
export const memory = signal<Memory>(tidy(null))
export const idOf = (entry: Recent) => (entry.words ? `words/${entry.words.toLowerCase()}` : entry.item ?? '')

// Changes the server hasn't been told of yet. They're made again on top of whatever another device left there.
let pending: Edit[] = [], sending: Promise<void> | null = null, owner = ''
const same = (a: unknown, b: unknown) => JSON.stringify(a) === JSON.stringify(b)

function keep(next: Memory) {
  if (same(next, memory.value)) return
  memory.value = next
  write(`remembered/${owner}`, next)
}

/** Gets what other devices have changed, and passes on what changed here. */
export function refresh(): Promise<void> {
  const user = accountKey(current.value), from = client.value
  if (owner !== user) { owner = user; pending = []; sending = null; memory.value = tidy(user ? read(`remembered/${user}`) : null) }
  if (sending) return sending
  if (!from) return Promise.resolve()
  let job: Promise<void> | null = null
  const isMine = () => sending === job && owner === user
  job = sending = (async () => {
    await null
    try {
      do {
        const edits = [...pending], found = await from.preferences()
        let theirs = tidy(null)
        try { theirs = tidy(JSON.parse(found.CustomPrefs?.bloom ?? 'null')) } catch { /* There's nothing yet. */ }
        const next = edits.reduce((x, edit) => edit(x), theirs)
        if (!isMine()) return
        if (!same(next, theirs)) await from.savePreferences({ Client: 'Bloom', CustomPrefs: { bloom: JSON.stringify(next) } })
        if (!isMine()) return
        pending = pending.slice(edits.length)
        keep(pending.reduce((x, edit) => edit(x), next))
      } while (pending.length)
    } catch { /* It's tried again with the next change. */ }
    if (sending === job) sending = null
  })()
  return job!
}

export function change(edit: Edit) {
  const next = edit(memory.value)
  if (same(next, memory.value)) return
  keep(next)
  pending.push(edit)
  refresh()
}

const add = (entry: Recent, words?: string): Edit => (kept) => {
  const gone = [idOf(entry), words ? idOf({ words }) : null]
  return { ...kept, recent: [entry, ...kept.recent.filter((x) => !gone.includes(idOf(x)))].slice(0, MOST_RECENT) }
}
/** Something was opened from search, which says more than the words that led to it. */
export const opened = (item: Item, words?: string) => change(add({ item: item.Id, type: item.Type, name: item.Name }, words))
export const searched = (words: string) => change(add({ words }))
export const forget = (id: string) => change((kept) => ({ ...kept, recent: kept.recent.filter((x) => idOf(x) !== id) }))
export const forgetAll = () => change((kept) => ({ ...kept, recent: [] }))

export const isHidden = (item: Item) => memory.value.hidden.some((x) => x.item === item.Id)
export const hide = (item: Item) => change((kept) => ({ ...kept, hidden: [{ item: item.Id, show: item.SeriesId }, ...kept.hidden.filter((x) => x.item !== item.Id)].slice(0, MOST_HIDDEN) }))
/** Watching a show puts what was taken out of it back. */
export const unhide = (item: Item) => change((kept) => ({ ...kept, hidden: kept.hidden.filter((x) => x.item !== item.Id && !(x.show && x.show === item.SeriesId)) }))
