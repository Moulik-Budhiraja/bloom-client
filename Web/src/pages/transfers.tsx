import { useEffect, useMemo, useRef, useState } from 'preact/hooks'
import { day } from '../api/format'
import { date, title } from '../api/item'
import type { Item } from '../api/types'
import { client } from '../state/accounts'
import { go, open, show } from '../state/app'
import { useIsActive, usePageTitle } from '../state/pages'
import { companion, connectSeerr, decide, decisions, getListing, latestRequest, seesAll, requestsEnabled, seerrIssue, seerrUser, type Decision, type SeerrRequest } from '../state/seerr'
import { canPrioritize, groupDownloads, measurements, prioritize, serverDownloads, stages, type Transfer, type Wish } from '../state/transfers'
import { poster } from '../ui/art'
import { openUnder, type Entry } from '../ui/menu'
import { metrics } from '../ui/metrics'
import { Cover } from '../ui/picture'
import { EmptyMessage, IconButton, PageTitle, RowTitle, Spinner, TextOption } from '../ui/pieces'
import { CardGrid } from '../ui/rows'
import { PageScroll } from '../ui/scroll'
import '../styles/transfers.css'

const routeId = (path: string) => path.slice(1).replace('/', '-')
const empty = groupDownloads([], [], [])

export function TransfersPage() {
  usePageTitle('Server downloads')
  const active = useIsActive(), owner = client.value, enabled = requestsEnabled.value, updated = latestRequest.value
  const [retry, setRetry] = useState(0), [groups, setGroups] = useState<typeof empty | null>(null), [issue, setIssue] = useState('')
  const names = useMemo(() => new Map<string, Item>(), [owner]), [, redraw] = useState(0)
  const refresh = () => setRetry((value) => value + 1)
  useEffect(() => { setGroups(null); setIssue('') }, [owner, enabled])
  useEffect(() => {
    if (!owner || !active || !enabled) return
    let timer = 0, stopped = false, supported = false
    const current = () => !stopped && owner === client.peek() && updated === latestRequest.peek()
    const loading = new Set<string>()
    const identify = async (list: string[]) => {
      const queue = list.filter((path) => !names.has(path) && !loading.has(path))
      for (const path of queue) loading.add(path)
      const load = async () => {
        while (current() && queue.length) {
          const path = queue.shift()!
          try {
            const item = await getListing(routeId(path))
            if (current()) { names.set(path, item); redraw((n) => n + 1) }
          } catch { /* The title can be retried on the next pass. */ }
          loading.delete(path)
        }
      }
      await Promise.all([load(), load(), load()])
    }
    let recent: Awaited<ReturnType<typeof serverDownloads>> | undefined, since = 0
    const update = async () => {
      let seconds = 12
      try {
        if (!await connectSeerr(true)) throw Error(seerrIssue.peek() || 'Connect to Seerr to see server downloads.')
        if (!current()) return
        const asks = recent && Date.now() - since < 12000 ? recent : serverDownloads().then((rows) => { since = Date.now(); return recent = rows })
        const [found, parts] = await Promise.all([asks, companion<Transfer[]>('').catch(() => null)])
        if (!current()) return
        if (Array.isArray(parts)) supported = true
        const next = groupDownloads(found.orders, found.live, Array.isArray(parts) ? parts : [], seesAll(seerrUser.peek()))
        setGroups(next)
        setIssue(supported && !parts ? 'Live progress is unavailable.' : '')
        identify([...new Set([...next.active, ...next.queued, ...next.waiting].map((one) => one.path).concat(next.added))])
        if (parts && (next.active.length || next.queued.length)) seconds = 3
      } catch (error) { if (current()) setIssue((error as Error).message) }
      if (current()) timer = window.setTimeout(update, seconds * 1000)
    }
    update()
    return () => { stopped = true; clearTimeout(timer) }
  }, [owner, active, enabled, updated, retry])

  const { active: live, queued, waiting, added } = groups ?? empty, width = metrics.value.poster
  const section = (heading: string, rows: Wish[], compact = false) => !!rows.length && <section>
    <RowTitle text={heading} />
    <div class={compact ? 'small-transfers' : 'live-transfers'}>{rows.map((wish) => <Download key={wish.path} wish={wish} item={names.get(wish.path)} compact={compact} refresh={refresh} />)}</div>
  </section>
  return <PageScroll><div class="server-downloads inset-x">
    <div>
      <PageTitle text="Server downloads" />
      {issue && <div class="soft" role="status">{issue} <TextOption title="Try again" onClick={refresh} /></div>}
    </div>
    {!enabled ? <EmptyMessage text="Requests are off in this browser." button="Settings" onClick={() => go({ page: 'settings', account: true })} /> : !groups ? !issue && <div class="empty"><Spinner /></div> :
      !live.length && !queued.length && !waiting.length && !added.length && <EmptyMessage text="There are no server downloads or requests." />}
    {section('In progress', live)}
    {section('Up next', queued, true)}
    {section('Requested', waiting, true)}
    {!!added.length && <section><RowTitle text="Recently added" /><CardGrid width={width} count={added.length} shape="poster" id={(i) => added[i]} card={(i) => {
      const item = names.get(added[i])
      return item ? { item, shape: 'poster', width } : null
    }} /></section>}
  </div></PageScroll>
}

const unique = (numbers: number[]) => [...new Set(numbers)].sort((a, b) => a - b)
function seasonName(seasons: number[]) {
  if (!seasons.length) return ''
  if (seasons.length === 1) return seasons[0] ? 'Season ' + seasons[0] : 'Specials'
  if (seasons.length > 2 && seasons[0] + seasons.length - 1 === seasons.at(-1)) return 'Seasons ' + seasons[0] + ' to ' + seasons.at(-1)
  return 'Seasons ' + seasons.join(', ')
}

function partName(part: Transfer, i: number) {
  if (!part.episodes?.length) return 'Download ' + (i + 1)
  const seasons = unique(part.episodes.map((one) => one.seasonNumber)), episodes = unique(part.episodes.map((one) => one.episodeNumber))
  if (seasons.length > 1) return seasonName(seasons)
  return 'S' + seasons[0] + ' E' + (episodes.length > 2 && episodes[0] + episodes.length - 1 === episodes.at(-1) ? episodes[0] + '–' + episodes.at(-1) : episodes.join(', '))
}

function Reading({ part, name, compact }: { part: Transfer; name: string; compact: boolean }) {
  const { stopped, track, amount, rate } = measurements(part)
  const text = [name, amount || (compact ? 'Queued' : '')].filter(Boolean).join(' · ')
  return <div class="transfer-reading">
    {!compact && <>
      <strong>{stages[part.stage]}</strong>
      <div class={'transfer-meter' + (stopped ? ' stopped' : '')} role="progressbar" aria-label={[stages[part.stage], name].filter(Boolean).join(' ')} aria-valuenow={track == null ? undefined : Math.round(track * 100)}>
        <span class={track == null ? 'moving' : ''} style={track == null ? {} : { width: track * 100 + '%' }} />
      </div>
    </>}
    <div class="transfer-measure numbers"><span>{text}</span><span>{rate}</span></div>
  </div>
}

const labels = { stop: 'Stop download and cancel request', approve: 'Approve', decline: 'Decline', retry: 'Try again', cancel: 'Cancel request' }
function Download({ wish, item, compact, refresh }: { wish: Wish; item?: Item; compact: boolean; refresh: () => void }) {
  const [expanded, setExpanded] = useState(false), busy = useRef(false)
  const owner = client.value, user = seerrUser.value, { parts, orders, path } = wish
  const multiple = parts.length > 1, count = compact ? 1 : 3, shown = expanded ? parts : parts.slice(0, count)
  const isShow = path.startsWith('/tv/'), name = item ? title(item) : isShow ? 'Show' : 'Movie'
  const seasons = unique([...orders.flatMap((r) => r.seasons?.map((one) => one.seasonNumber) ?? []), ...parts.flatMap((part) => part.episodes?.map((one) => one.seasonNumber) ?? [])])
  const people = seesAll(user) ? [...new Set(orders.map((r) => r.requestedBy?.id !== user?.id && r.requestedBy?.displayName))] : []
  const subtitle = [seasonName(seasons) || (isShow ? 'Show' : 'Movie'), !seasons.length && item?.ProductionYear, ...new Set(parts.map((one) => one.quality)), ...people].filter(Boolean).join(' · ')
  const waiting = orders.filter((one) => one.status === 1), release = date(item?.PremiereDate)
  const reason = waiting.length ? 'Waiting for approval' : orders.some((one) => one.status === 4) ? 'The request failed' : release && release.getTime() > Date.now() ? 'Out ' + day(release) : 'No download found yet'
  const perform = async (run: () => Promise<void>, success?: string) => {
    if (busy.current || owner !== client.peek() || user !== seerrUser.peek()) return
    busy.current = true
    try { await run(); if (owner === client.peek() && success) show(success) }
    catch (error) { if (owner === client.peek()) show((error as Error).message) }
    finally { busy.current = false; if (owner === client.peek()) refresh() }
  }
  const answer = (order: SeerrRequest, action: Decision) => {
    const cancelling = action === 'cancel'
    const run = () => perform(() => decide(order, action), cancelling && order.status === 2 ? 'Request cancelled. What’s already downloading may still arrive.' : undefined)
    if (action === 'stop') show('Stop downloading ' + name + ', delete the unfinished file and cancel the request?', [{ title: 'Stop and delete', run }, { title: 'Keep downloading', run: () => {} }])
    else if (cancelling || action === 'decline') show(labels[action] + ' for ' + name + '?', [{ title: labels[action], run }, { title: 'Keep request', run: () => {} }])
    else run()
  }
  const entries: Entry[] = []
  if (seesAll(user)) parts.forEach((part, i) => {
    if (canPrioritize(part)) {
      const what = multiple ? partName(part, i) : 'download'
      entries.push({ title: part.priority ? 'Return ' + what + ' to normal priority' : 'Prioritize ' + what, run: () => perform(() => prioritize(part)) })
    }
  })
  for (const order of orders) {
    const what = orders.length > 1 ? ' · ' + (seasonName(order.seasons?.map((one) => one.seasonNumber) ?? []) || order.requestedBy?.displayName || order.id) : ''
    for (const action of decisions(order, user)) entries.push({ id: action + order.id, title: labels[action] + what, run: () => answer(order, action) })
  }
  return <div class={'server-download' + (compact ? ' short' : '')}>
    <button class="transfer-title" type="button" onClick={() => item ? open(item) : go({ page: 'request', id: routeId(path) })}>
      <span class="picture">{owner && item && <Cover item={item} art={poster(item, owner, 240)} />}</span>
      <span><strong>{name}</strong><span class="soft">{subtitle}</span>
        {!parts.length ? <span>{reason}</span> : compact && !multiple ? <span>{measurements(parts[0]).amount || 'Queued'}</span> : null}
      </span>
    </button>
    {!!parts.length && (!compact || multiple) && <div class="transfer-parts">
      {shown.map((part, i) => <Reading key={part.id} part={part} name={multiple ? partName(part, i) : ''} compact={compact} />)}
      {parts.length > count && <TextOption title={expanded ? 'Show less' : 'Show ' + (parts.length - count) + ' more'} onClick={() => setExpanded(!expanded)} padding={0} />}
      {!!waiting.length && <span class="soft">Waiting for approval · {seasonName(unique(waiting.flatMap((one) => one.seasons?.map((season) => season.seasonNumber) ?? [])))}</span>}
    </div>}
    <div class="transfer-actions">
      {parts.some((part) => part.priority) && <svg width="18" height="18" viewBox="0 0 18 18" fill="#85b8fb" role="img" aria-label="High priority"><path d="M11 1 3 10h5l-1 7 8-10h-5z" /></svg>}
      {!!entries.length && <IconButton icon="more" label={'Actions for ' + name} hasMenu box={44} onClick={(event) => openUnder(event.currentTarget, [{ entries }], { label: name, isEnd: true })} />}
    </div>
  </div>
}
