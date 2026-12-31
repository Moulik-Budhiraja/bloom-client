// What Bloom keeps with the account on the server, so that it's the same on the TV, the Mac and the phone: what was opened from search, and episodes taken out of Next up.
import { app } from './app.js'
import { accountKey, read, remove, write } from './store.js'

const MOST_RECENT = 12, MOST_HIDDEN = 200
const key = () => `remembered ${accountKey(app.account)}`
const tidy = (kept) => ({ recent: (kept && kept.recent) || [], hidden: (kept && kept.hidden) || [] })
export const memory = () => tidy(read(key()))
export const idOf = (entry) => (entry.words ? `words/${entry.words.toLowerCase()}` : entry.item)

// Changes the server hasn't been told of yet. They're made again on top of whatever another device left there.
const changes = new Map()
function pending() {
  const id = key()
  if (!changes.has(id)) changes.set(id, { edits: [] })
  return changes.get(id)
}
export function forgetAccount() { changes.delete(key()); remove(key()) }

export function change(edit) {
  if (!app.account) return
  const now = memory(), next = edit(now)
  if (JSON.stringify(next) === JSON.stringify(now)) return
  write(key(), next)
  pending().edits.push(edit)
  refresh()
}

/** Gets what other devices have changed, and passes on what changed here. */
export function refresh() {
  const { client } = app, state = pending()
  if (state.sending && state.client === client) return state.sending
  state.client = client
  const isMine = () => app.client === client && state.sending === job
  const job = state.sending = (async () => {
    await null
    try {
      do {
        const edits = state.edits.slice(), theirs = tidy(await client.memory())
        let next = edits.reduce((x, edit) => edit(x), theirs)
        if (!isMine()) return
        if (JSON.stringify(next) !== JSON.stringify(theirs)) await client.saveMemory(next)
        if (!isMine()) return
        state.edits.splice(0, edits.length)
        next = state.edits.reduce((x, edit) => edit(x), next)
        write(key(), next)
      } while (state.edits.length)
    } catch (e) { /* It's tried again with the next change. */ }
    finally {
      if (state.sending === job) {
        state.sending = state.client = null
        if (!state.edits.length && app.client === client) changes.delete(key())
      }
    }
  })()
  return job
}

const add = (entry, words) => (kept) => {
  const gone = [idOf(entry), words ? idOf({ words }) : null]
  return Object.assign({}, kept, { recent: [entry].concat(kept.recent.filter((x) => !gone.includes(idOf(x)))).slice(0, MOST_RECENT) })
}
/** Something was opened from search, which says more than the words that led to it. */
export const opened = (item, words) => change(add({ item: item.Id, type: item.Type, name: item.Name }, words))
export const searched = (words) => change(add({ words }))
export const forget = (id) => change((kept) => Object.assign({}, kept, { recent: kept.recent.filter((x) => idOf(x) !== id) }))
export const forgetAll = () => change((kept) => Object.assign({}, kept, { recent: [] }))

export const isHidden = (item) => memory().hidden.some((x) => x.item === item.Id)
export const hide = (item) => change((kept) => Object.assign({}, kept, { hidden: [{ item: item.Id, show: item.SeriesId }].concat(kept.hidden.filter((x) => x.item !== item.Id)).slice(0, MOST_HIDDEN) }))
/** Watching a show puts what was taken out of it back. */
export const unhide = (item) => change((kept) => Object.assign({}, kept, { hidden: kept.hidden.filter((x) => x.item !== item.Id && !(x.show && x.show === item.SeriesId)) }))
