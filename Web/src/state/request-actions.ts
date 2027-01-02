import { effect, signal } from '@preact/signals'
import { left, longDate } from '../api/format'
import { title } from '../api/item'
import type { Item } from '../api/types'
import { client } from './accounts'
import { go, libraryChanged, notice, show, type Action } from './app'
import { addLayer, dropLayer, page } from './router'
import { catalogSeries } from './taste'
import { canRequest, choicesFor, copyInLibrary, decide, decisions, getListing, latestRequest, markFor, ordersFor, pathFor, requestId, requestPath, requests, requestTitle, seerrUser, type SeerrRequest } from './seerr'

export const transfers = () => go({ page: 'transfers' })
export async function submitRequest(item: Item, seasons?: number[], again = false) {
  const owner = client.peek()
  try {
    const response = await requestTitle(item, seasons, again)
    if (owner === client.peek()) show(response.status === 1 ? 'Waiting for approval' : 'Requested ' + title(item), [{ title: 'Server downloads', run: transfers }], 6)
  } catch (error) { if (owner === client.peek()) show((error as Error).message) }
}

export const picking = signal<{ item: Item; again: boolean; owner: typeof client.value } | null>(null)
export function pickSeasons(item: Item, again = false) {
  if (picking.peek()) return
  picking.value = { item, again, owner: client.peek() }
  addLayer('seasons', () => { picking.value = null })
}
export function finishSeasons(seasons?: number[]) {
  const choice = picking.peek()
  if (!choice) return
  picking.value = null
  dropLayer('seasons')
  if (seasons && client.peek() === choice.owner) submitRequest(choice.item, seasons, choice.again)
}

async function requestFromMenu(item: Item) {
  const here = page.peek(), owner = client.peek(), user = seerrUser.peek()
  const current = () => owner === client.peek() && user === seerrUser.peek() && here === page.peek()
  try {
    // A search card can be older than the library and often has no season list.
    const found = await getListing(requestId(item))
    if (!current() || !user) return
    if (found.Type === 'Series') {
      if (found.Seerr!.mediaInfo?.status === 5 || !choicesFor(found.Seerr!, user).some((one) => !one.state)) return show('There are no more seasons to request.')
      return pickSeasons(found)
    }
    const copy = await copyInLibrary(found)
    if (!current()) return
    if (copy) return show(title(copy) + ' is in your library.', [{ title: 'Details', run: () => go({ page: 'title', id: copy.Id }) }], 6)
    if ((found.Seerr?.mediaInfo?.status ?? 1) > 1) return show('Check Server downloads for this title.', [{ title: 'Server downloads', run: transfers }], 6)
    await submitRequest(found)
  } catch (error) { if (current()) show((error as Error).message) }
}

export function seerrPage(item: Item, address?: string) {
  const path = pathFor(item)
  if (!address || !path || item.Type === 'Person') return
  try {
    const url = new URL(address)
    if (url.protocol === 'https:' && !url.username && !url.password && !url.search && !url.hash) return url.href.replace(/\/+$/, '') + path
  } catch { /* This server hasn't published a valid address. */ }
}

export function requestActions(item: Item, onPage: boolean): Action[] {
  const user = seerrUser.value, owner = client.value, mark = markFor(item), series = item.Type === 'Series', actions: Action[] = []
  if (!user || !owner) return []
  const current = () => owner === client.peek() && user === seerrUser.peek()
  if (!item.Seerr && series && canRequest(user, true)) {
    const known = pathFor(item) ? item : catalogSeries(owner, item.Id)
    if (known && pathFor(known)) actions.push({ title: 'Request more seasons…', run: () => { if (current()) requestFromMenu(known) } })
    return actions
  }
  if (!mark) return []
  if (!onPage && canRequest(user, series) && (mark === '+' || series && !['Failed', 'Available'].includes(mark))) {
    actions.push({ title: !series ? 'Request' : mark === '+' ? 'Request seasons…' : 'Request more seasons…', run: () => { if (current()) requestFromMenu(item) } })
  }
  const cancellable = ordersFor(item).filter((order) => decisions(order, user).includes('cancel'))
  if (cancellable.length) {
    const label = cancellable.length === 1 ? 'Cancel request' : 'Cancel ' + cancellable.length + ' requests'
    actions.push({ title: label, run: () => {
      if (!current()) return
      show(label + ' for ' + title(item) + '?', [{ title: label, run: async () => {
        try {
          for (const one of cancellable) {
            if (!current()) return
            const fresh = ordersFor(item).find((r) => r.id === one.id)
            if (!fresh || fresh.status !== one.status) throw Error('This request has changed. Check Server downloads.')
            await decide(fresh, 'cancel')
          }
          if (current()) show(cancellable.some((one) => one.status === 2) ? 'Request cancelled. What’s already downloading may still arrive.' : 'Request cancelled.')
        } catch (error) { if (current()) show((error as Error).message) }
      } }, { title: 'Keep', run: () => {} }])
    } })
  }
  const link = seerrPage(item, user.applicationUrl)
  if (link) actions.push({ title: 'Open in Seerr', run: () => window.open(link, '_blank', 'noopener,noreferrer') })
  return actions
}

export function requestStatus(item: Item, mark: string, now = Date.now()) {
  if (mark === 'Pending') return 'Waiting for approval'
  if (mark === 'Failed') return 'Request failed'
  if (mark === 'Available') return 'Check library'
  if (mark.endsWith('%')) {
    if (mark === '100%') return 'Adding to library'
    const files = [...ordersFor(item).flatMap((one) => one.media?.downloadStatus ?? []), ...item.Seerr?.mediaInfo?.downloadStatus ?? []]
    const until = Math.max(0, ...files.map((one) => Date.parse(one.estimatedCompletionTime ?? '') || 0))
    if (until > now) return mark + ', ' + left((until - now) / 1000)
  }
  if (mark === 'Requested') {
    const dates = item.Seerr?.releases?.results?.flatMap((one) => one.release_dates ?? []) ?? []
    const home = dates.filter((date) => date.type === 4 || date.type === 5).map((one) => Date.parse(one.release_date ?? '')).filter(Number.isFinite)
    const date = home.length ? Math.min(...home) : Date.parse(item.PremiereDate ?? '')
    if (date > now) return 'Requested, out ' + longDate(new Date(date))
  }
  return mark
}

export function arrived(previous: SeerrRequest[], next: SeerrRequest[], user: number) {
  const waiting = new Set(next.filter((one) => one.status !== 5 && one.media?.status !== 5).map((one) => one.id))
  return previous.filter((one) => one.requestedBy?.id === user && [1, 2].includes(one.status) && one.media?.status !== 5 && !waiting.has(one.id) && requestPath(one))
}

/** Keep card badges current while browsing. Losing a request from the list is not proof of an arrival. */
export function followRequests() {
  return effect(() => {
    const owner = client.value, user = seerrUser.value
    if (!user || !owner) { if (picking.peek()) finishSeasons(); return }
    let stopped = false, timer = 0, turn = 0, previous: SeerrRequest[] = []
    const update = async () => {
      const mine = ++turn
      const current = () => !stopped && mine === turn && owner === client.peek() && user === seerrUser.peek()
      let seconds = 60
      try {
        if (document.hidden || !navigator.onLine) return
        const rows = await requests(true)
        if (!current()) return
        const pending = rows.filter((one) => [1, 2].includes(one.status) && one.media?.status !== 5)
        seconds = pending.some((one) => one.media?.downloadStatus?.length) ? 15 : pending.length ? 60 : 300
        const gone = arrived(previous, rows, user.id)
        // Keep each open row until we can confirm its arrival or rule it out.
        previous = [...pending, ...gone]
        for (const one of gone) {
          if (!current()) return
          try {
            const item = await getListing(requestPath(one).slice(1).replace('/', '-'))
            if (!current()) return
            const media = item.Seerr!.mediaInfo
            const available = new Set(media?.seasons?.filter((season) => season.status === 5).map((season) => season.seasonNumber))
            const parts = one.seasons?.filter((season) => available.has(season.seasonNumber)) ?? []
            const ready = item.Type === 'Series' ? parts.length > 0 : media?.status === 5
            const copy = ready && await copyInLibrary(item)
            if (!current()) return
            // Seerr can finish before Jellyfin's scan makes the copy visible.
            if (ready && !copy) { seconds = Math.min(seconds, 60); continue }
            previous = previous.filter((row) => row.id !== one.id)
            if (!copy) continue
            libraryChanged()
            if (!notice.peek()) show((parts.length === 1 ? 'Season ' + parts[0].seasonNumber + ' of ' : '') + title(item) + ' is in your library now.')
          } catch { seconds = Math.min(seconds, 60) }
        }
      } catch { /* Retry when the server is back. */ }
      finally { if (current()) timer = window.setTimeout(update, seconds * 1000) }
    }
    const refresh = () => { turn++; clearTimeout(timer); timer = window.setTimeout(update, 1000) }
    const stop = effect(() => { latestRequest.value; refresh() })
    document.addEventListener('visibilitychange', refresh)
    window.addEventListener('online', refresh)
    return () => { stopped = true; stop(); clearTimeout(timer); document.removeEventListener?.('visibilitychange', refresh); window.removeEventListener('online', refresh) }
  })
}
