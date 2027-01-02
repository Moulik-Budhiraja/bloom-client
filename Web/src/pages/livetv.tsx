import { useLayoutEffect, useRef, useState } from 'preact/hooks'
import type { Query } from '../api/client'
import { date, programStart, stillOn, title } from '../api/item'
import type { Item, RecordingTimer } from '../api/types'
import { accountKey, client, current } from '../state/accounts'
import { libraries, libraryChanged, openId, show, showsBack } from '../state/app'
import { lastTab, LIVE_TABS as TABS, saveTab, type LiveTab as Tab } from '../state/library'
import { keyFor, store, useLoaded, usePageTitle, type Request } from '../state/pages'
import { hashOf, lookUp } from '../state/router'
import type { CardProps } from '../ui/card'
import { metrics } from '../ui/metrics'
import { Choices, EmptyMessage, PageTitle, RowTitle, TextOption } from '../ui/pieces'
import { programCard } from '../ui/program'
import { CardGrid, Row } from '../ui/rows'
import { PageScroll } from '../ui/scroll'
import { Guide, useNow } from './livetv-guide'

export function LiveTVPage({ id }: { id: string }) {
  const key = `${accountKey(current.value)}/${id}`
  const known = libraries.value.find((one) => one.Id === id) ?? lookUp(id), { value, failure } = useLoaded<Item>(known?.Name ? null : { key: `item/${id}`, fetch: (from) => from.item(id) })
  const library = known?.Name ? known : value, { isCompact, nav } = metrics.value, [tab, setTab] = useState<Tab>(() => lastTab(key, TABS)), page = useRef<HTMLDivElement>(null), wasOnTab = useRef(false)
  usePageTitle(library && title(library))
  // The guide has a frame of its own, so the tabs are made anew. The keyboard stays on the one that was chosen.
  useLayoutEffect(() => { if (wasOnTab.current) page.current?.querySelector<HTMLElement>('[role=tab][aria-selected=true]')?.focus({ preventScroll: true }) }, [tab])
  if (!library) return failure ? <PageScroll><div class="inset-x"><EmptyMessage text={failure} button="Try again" onClick={libraryChanged} /></div></PageScroll> : null
  const choose = (next: Tab) => { wasOnTab.current = document.activeElement?.getAttribute('role') === 'tab'; saveTab(key, next); setTab(next) }
  const top = (
    <div class="live-top">
      {(!isCompact || showsBack.value) && <PageTitle text={title(library)} />}
      <Choices options={TABS.map((one) => [one, one] as const)} value={tab} onChange={choose} size={nav} isTabs label={title(library)} />
    </div>
  )
  return (
    <div class="fill" ref={page}>
      {tab === 'Guide' ? <div class="guide-page">{top}<Guide /></div> : (
        <PageScroll>
          <div class="live">
            {top}
            <div class="appears" role="tabpanel" aria-label={tab} key={tab}>{tab === 'On now' ? <OnNow /> : tab === 'Recordings' ? <Recordings /> : <Scheduled />}</div>
          </div>
        </PageScroll>
      )}
    </div>
  )
}

interface Shelf { name: string; items: Item[] }
const KINDS: [string, Query][] = [
  ['Playing now', { isAiring: true }], ['Movies', { isMovie: true, hasAired: false }], ['Shows', { isSeries: true, hasAired: false, isNews: false, isKids: false, isSports: false }],
  ['Sports', { isSports: true, hasAired: false }], ['Kids', { isKids: true, hasAired: false }], ['News', { isNews: true, hasAired: false }],
]
const onNowRequest: Request<Shelf[]> = {
  key: 'live', fetch: async (from) => {
    const old = store.get<Shelf[]>(keyFor('live'))
    const [channels, ...lists] = await Promise.all([from.channels(), ...KINDS.map(([name, query]) => from.programs(query).catch(() => stillOn(old?.find((row) => row.name === name)?.items ?? [])))])
    const [now, ...later] = KINDS.map(([name], i): Shelf => ({ name, items: lists[i] }))
    return [now, { name: 'Channels', items: channels }, ...later].filter((one) => one.items.length)
  },
}

function OnNow() {
  // Programs change while the page is open.
  const { value, failure } = useLoaded(onNowRequest, { age: 0, every: 60 }), { square, still } = metrics.value
  useNow()
  if (!value || !value.length) return value || failure ? <div class="inset-x"><EmptyMessage text={value ? 'There are no channels on this server.' : failure!} button={value ? undefined : 'Try again'} onClick={libraryChanged} /></div> : null
  return (
    <div class="stack">
      {value.map(({ name, items }) => {
        const isChannels = name === 'Channels', width = isChannels ? square : still
        return <Row key={name} title={name} items={items} width={width} card={(item): CardProps => (isChannels ? { item, shape: 'square', width, subtitle: item.CurrentProgram ? title(item.CurrentProgram) : '', plays: true } : programCard(item, width))} />
      })}
    </div>
  )
}

const recordingsRequest: Request<Item[]> = { key: 'recordings', fetch: (from) => from.recordings() }
function Recordings() {
  // Servers don't say when a recording starts or ends.
  const { value, failure } = useLoaded(recordingsRequest, { age: 0, every: 10 }), { still } = metrics.value
  const card = (item: Item): CardProps => {
    const when = item.Status === 'InProgress' ? 'Recording now' : (programStart(item) ?? date(item.DateCreated))?.toLocaleDateString([], { month: 'short', day: 'numeric' })
    return { item, shape: 'wide', subtitle: [item.EpisodeTitle, when].filter(Boolean).join(' · '), plays: true }
  }
  return (
    <div class="inset-x">
      {value?.length ? <CardGrid count={value.length} width={still} shape="wide" card={(i) => card(value[i])} /> : value ? <EmptyMessage text="Nothing has been recorded yet." /> : failure && <EmptyMessage text={failure} button="Try again" onClick={libraryChanged} />}
    </div>
  )
}

interface Timers { single: RecordingTimer[]; series: RecordingTimer[] }
export const timersRequest: Request<Timers> = {
  key: 'timers', fetch: async (from) => {
    const old = store.get<Timers>(keyFor('timers'))
    const [one, many] = await Promise.allSettled([from.timers(), from.seriesTimers()])
    if (one.status === 'rejected' && many.status === 'rejected') throw one.reason
    const single = one.status === 'fulfilled' ? one.value : old?.single ?? [], series = many.status === 'fulfilled' ? many.value : old?.series ?? []
    // One episode of a series that isn't wanted stays with the server, so that it isn't set to record again.
    return { single: single.filter((one) => one.Status !== 'Cancelled').sort((a, b) => (a.StartDate ?? '').localeCompare(b.StartDate ?? '')), series }
  },
}
const startOf = (timer: RecordingTimer) => date(timer.StartDate)?.toLocaleString([], { weekday: 'long', month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' }) ?? ''

function Scheduled() {
  // A line goes as soon as it's cancelled. The server answers only when it has gone through every episode of a series.
  const { value, failure } = useLoaded(timersRequest, { age: 0, every: 10 }), [gone, setGone] = useState<string[]>([])
  if (!value) return failure ? <div class="inset-x"><EmptyMessage text={failure} button="Try again" onClick={libraryChanged} /></div> : null
  const isGone = (id?: string) => !!id && gone.includes(id), single = value.single.filter((one) => !isGone(one.Id) && !isGone(one.SeriesTimerId)), series = value.series.filter((one) => !isGone(one.Id))
  const cancel = async (id: string, isSeries: boolean) => {
    setGone((old) => [...old, id])
    try {
      await (isSeries ? client.value?.cancelSeriesTimer(id) : client.value?.cancelTimer(id))
      libraryChanged()
    } catch {
      setGone((old) => old.filter((one) => one !== id))
      show("The server didn't cancel that recording.")
    }
  }
  return (
    <div class="scheduled">
      {!single.length && !series.length && <EmptyMessage text="Nothing is set to record. Choose a program in the guide to record it." />}
      {single.length > 0 && <TimerLines name="Coming up" opens timers={single} when={startOf} onCancel={(id) => cancel(id, false)} />}
      {series.length > 0 && <TimerLines name="Series" timers={series} when={(timer) => (timer.RecordNewOnly ? 'New episodes' : 'Every episode')} onCancel={(id) => cancel(id, true)} />}
    </div>
  )
}
function TimerLines({ name, timers, when, onCancel, opens }: { name: string; opens?: boolean; timers: RecordingTimer[]; when: (timer: RecordingTimer) => string; onCancel: (id: string) => void }) {
  const { isCompact, body } = metrics.value
  return (
    <section>
      <RowTitle text={name} />
      <ul>
        {timers.map((timer) => (
          <li key={timer.Id}>
            <div><b>{opens && timer.ProgramId
              ? <a class="word-link" href={hashOf({ page: 'title', id: timer.ProgramId })} onClick={(event) => { if (event.metaKey || event.ctrlKey || event.shiftKey) return; event.preventDefault(); openId(timer.ProgramId, 'Program', timer.Name) }}>{timer.Name}</a>
              : timer.Name}</b>{!isCompact && <span>{timer.ChannelName}</span>}<span>{when(timer)}</span></div>
            <TextOption title="Cancel" label={`Cancel ${timer.Name ?? ''}`} size={body} onClick={() => { if (timer.Id) onCancel(timer.Id) }} />
          </li>
        ))}
      </ul>
    </section>
  )
}
