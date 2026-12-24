// What Bloom keeps with the account on the server, so that it's the same on the TV, the Mac and the phone: what was opened from search, and episodes taken out of Next up.
import { app } from './app.js'
import { read, write } from './store.js'

const MOST_RECENT = 12, MOST_HIDDEN = 200
const key = () => `remembered ${app.account.user}`
const tidy = (kept) => ({ recent: (kept && kept.recent) || [], hidden: (kept && kept.hidden) || [] })
export const memory = () => tidy(read(key()))
export const idOf = (entry) => (entry.words ? `words/${entry.words.toLowerCase()}` : entry.item)

// Changes the server hasn't been told of yet. They're made again on top of whatever another device left there.
let pending = [], sending = null, owner = ''

export function change(edit) {
  if (owner !== app.account.user) { owner = app.account.user; pending = []; sending = null }
  const now = memory(), next = edit(now)
  if (JSON.stringify(next) === JSON.stringify(now)) return
  write(key(), next)
  pending.push(edit)
  refresh()
}

/** Gets what other devices have changed, and passes on what changed here. */
export function refresh() {
  const { client } = app, { user } = app.account
  if (owner !== user) { owner = user; pending = []; sending = null }
  if (sending) return sending
  const isMine = () => sending === job && app.account && app.account.user === user
  const job = sending = (async () => {
    await null
    try {
      do {
        const edits = pending.slice(), theirs = tidy(await client.memory())
        let next = edits.reduce((x, edit) => edit(x), theirs)
        if (!isMine()) return
        if (JSON.stringify(next) !== JSON.stringify(theirs)) await client.saveMemory(next)
        if (!isMine()) return
        pending = pending.slice(edits.length)
        next = pending.reduce((x, edit) => edit(x), next)
        write(key(), next)
      } while (pending.length)
    } catch (e) { /* It's tried again with the next change. */ }
    if (sending === job) sending = null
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
