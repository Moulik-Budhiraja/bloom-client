// Channels down the side and time across the top.
import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from 'preact/hooks'
import type { Client } from '../api/client'
import { time } from '../api/format'
import { programEnd, programStart, title } from '../api/item'
import type { Item } from '../api/types'
import { client } from '../state/accounts'
import { libraryChanged, notice, play, selection, show, type Action } from '../state/app'
import { useIsActive, useLoaded } from '../state/pages'
import { poster } from '../ui/art'
import { openItemMenu, useItemMenu } from '../ui/card'
import { Icon } from '../ui/icons'
import { menu, openAt, partOf } from '../ui/menu'
import { metrics } from '../ui/metrics'
import { Picture } from '../ui/picture'
import { Choices, EmptyMessage, IconButton, SolidButton, TextOption, usePresence } from '../ui/pieces'
import { glass } from '../ui/scroll'

/** The time, for as long as the page is in front. */
export function useNow() {
  const [now, setNow] = useState(() => Date.now()), isActive = useIsActive()
  useEffect(() => {
    if (!isActive) return
    const look = () => setNow(Date.now()), timer = setInterval(look, 20_000)
    look()
    return () => clearInterval(timer)
  }, [isActive])
  return now
}

// MARK: Recording

async function record(program: Item, isSeries = false) {
  try {
    await client.value?.record(program.Id, isSeries)
    const name = title(program), isLater = (programStart(program)?.getTime() ?? 0) > Date.now()
    show(isSeries ? `Every episode of ${name} will be recorded` : isLater ? `${name} will be recorded` : `Recording ${name}`)
    libraryChanged()
  } catch { show("The server couldn't schedule that recording.") }
}
async function cancelRecording(program: Item, isSeries = false) {
  try {
    if (isSeries && program.SeriesTimerId) await client.value?.cancelSeriesTimer(program.SeriesTimerId); else if (program.TimerId) await client.value?.cancelTimer(program.TimerId)
    show('Recording cancelled')
    libraryChanged()
  } catch { show("The server didn't cancel that recording.") }
}
function recordActions(program: Item): Action[] {
  const list: Action[] = [program.TimerId ? { title: "Don't record", run: () => cancelRecording(program) } : { title: 'Record', run: () => record(program) }]
  if (program.IsSeries) list.push(program.SeriesTimerId ? { title: 'Stop recording the series', run: () => cancelRecording(program, true) } : { title: 'Record the series', run: () => record(program, true) })
  return list
}

// MARK: The guide

const HOURS = 12, MINUTE = 6, HOUR = 60 * MINUTE, ROW = 74, LINE = ROW + 6, HEAD = 32, HALF_HOUR = 1_800_000
const halfHour = (at: number) => Math.floor(at / HALF_HOUR) * HALF_HOUR
const across = (from: number, to: number) => (to - from) / 60_000 * MINUTE
const dayAfter = (days: number, hour = 0) => { const now = new Date(); return new Date(now.getFullYear(), now.getMonth(), now.getDate() + days, hour) }

async function fetchGuide(from: Client, channels: Item[], start: number, end: number): Promise<Item[]> {
  const names = new Map(channels.map((one) => [one.Id, one.Name]))
  // Only what the guide shows, because half a day of many channels would be a lot to keep. The server leaves out what the channel is called.
  return (await from.guide([...names.keys()], new Date(start), new Date(end))).map(({ Id, Name, Type, ChannelId, StartDate, EndDate, EpisodeTitle, IsSeries, TimerId, SeriesTimerId }) => ({ Id, Name, Type, ChannelId, ChannelName: names.get(ChannelId ?? ''), StartDate, EndDate, EpisodeTitle, IsSeries, TimerId, SeriesTimerId }))
}

interface Slot { program: Item; from: number; to: number }
/** The lines and the hours that are on screen, or close to it. */
interface Near { top: number; bottom: number; left: number; right: number }

export function Guide() {
  const { margin, nav, isCompact, width, height } = metrics.value, edge = margin + (isCompact ? 84 : 190), now = useNow(), isActive = useIsActive()
  /** Another day's evening. Without one, the guide starts at the present and moves along with it. */
  const [chosen, setChosen] = useState<number | null>(null), start = chosen ?? halfHour(now), end = start + HOURS * 2 * HALF_HOUR
  const channels = useLoaded<Item[]>({ key: 'live/channels', fetch: (from) => from.channels() }, { age: 0 }), list = channels.value ?? [], ids = list.map((one) => one.Id)
  const guide = useLoaded<Item[]>(ids.length ? { key: `live/guide/${chosen ?? 'now'}`, fetch: (from) => fetchGuide(from, list, start, end) } : null, { age: 0, depends: `${start}/${ids}` })
  const slots = useMemo(() => {
    const all = new Map<string, Slot[]>()
    for (const program of guide.value ?? []) {
      const from = programStart(program)?.getTime(), to = programEnd(program)?.getTime(), channel = program.ChannelId ?? ''
      if (!from || !to) continue
      if (!all.has(channel)) all.set(channel, [])
      all.get(channel)!.push({ program, from, to })
    }
    return all
  }, [guide.value])
  const [selected, setSelected] = useState<Item | null>(null), [room, setRoom] = useState(0), failure = channels.failure ?? guide.failure

  const scroller = useRef<HTMLDivElement>(null), [near, setNear] = useState<Near>({ top: 0, bottom: Math.ceil(2 * height / LINE), left: 0, right: Math.ceil(2 * width / HOUR) })
  const look = () => {
    const { scrollTop, scrollLeft, clientWidth, clientHeight } = scroller.current!
    // In steps of a few lines, so that most of the way nothing has to be made.
    const next: Near = { top: Math.floor((scrollTop - clientHeight) / LINE / 4) * 4, bottom: Math.ceil((scrollTop + 2 * clientHeight) / LINE / 4) * 4, left: Math.floor((scrollLeft - clientWidth) / HOUR), right: Math.ceil((scrollLeft + 2 * clientWidth) / HOUR) }
    setNear((old) => (old.top === next.top && old.bottom === next.bottom && old.left === next.left && old.right === next.right ? old : next))
  }
  useLayoutEffect(() => { const watcher = new ResizeObserver(look); watcher.observe(scroller.current!); return () => watcher.disconnect() }, [])
  // Nothing scrolls under the bar here.
  useLayoutEffect(() => { if (isActive) glass.value = 0 }, [isActive])

  // Another day opens at its start. When the guide itself moves on by half an hour, whoever has scrolled ahead stays where they are.
  const last = useRef({ start, chosen })
  useLayoutEffect(() => {
    const element = scroller.current!, old = last.current
    last.current = { start, chosen }
    if (old.chosen !== chosen) element.scrollLeft = 0; else if (element.scrollLeft > 0) element.scrollLeft -= across(old.start, start)
  }, [start, chosen])
  const days = Array.from({ length: 7 }, (_, i) => [i, i ? dayAfter(i).toLocaleDateString([], { weekday: 'long' }) : 'Today'] as const)
  const day = days.findIndex(([i]) => new Date(start).toDateString() === dayAfter(i).toDateString())
  const choose = (i: number) => { const next = i ? dayAfter(i, 18).getTime() : null; if (next === chosen) scroller.current?.scrollTo({ left: 0, behavior: 'smooth' }); setChosen(next) }

  const hasKeyboard = useRef(false), cellOf = (program: Item) => scroller.current?.querySelector<HTMLElement>(`[data-id="${program.Id}"]`)
  const select = useCallback((program: Item, byKeyboard: boolean) => { hasKeyboard.current = byKeyboard; setSelected((old) => (old?.Id === program.Id ? null : program)) }, [])
  const close = (returnsFocus: boolean) => { if (selected && returnsFocus) cellOf(selected)?.focus({ preventScroll: true }); setSelected(null) }

  const nowAt = across(start, now), top = Math.max(0, near.top)
  return (
    <div class="guide" role="tabpanel" aria-label="Guide">
      <div class="guide-days"><Choices options={days} value={day} onChange={choose} size={nav} label="Day" /></div>
      {failure ? <div class="inset-x"><EmptyMessage text={failure} button="Try again" onClick={libraryChanged} /></div> : channels.value && !list.length && <div class="inset-x"><EmptyMessage text="There are no channels on this server." /></div>}
      <div class="guide-scroll" ref={scroller} tabIndex={-1} onScroll={look} style={{ '--edge': `${edge}px`, scrollPadding: `${HEAD + 6}px 12px ${room + 12}px ${edge + 12}px` }}>
        <div class="guide-sheet" style={{ width: edge + HOURS * HOUR + margin, paddingBottom: `calc(${80 + room}px + var(--footer))` }}>
          <div class="guide-times">
            <span class="guide-corner" />
            {Array.from({ length: HOURS * 2 }, (_, i) => <span key={i} style={{ width: HOUR / 2 }}>{time(new Date(start + i * HALF_HOUR))}</span>)}
            {/* The present is a short mark among the times. A line down the whole guide would run through the titles, so each program's own shading shows how far along it is. */}
            {nowAt >= 0 && nowAt < HOURS * HOUR && <i class="guide-now" style={{ left: edge + nowAt - 1.5 }} />}
          </div>
          <div class="guide-lines appears" key={channels.value ? 'lines' : 'none'} style={{ height: list.length * LINE }}>
            {list.slice(top, near.bottom).map((channel, i) => (
              <GuideLine key={channel.Id} channel={channel} slots={slots.get(channel.Id)} top={(top + i) * LINE} edge={edge} start={start} now={now} from={Math.max(start, start + near.left * 2 * HALF_HOUR)} to={Math.min(end, start + near.right * 2 * HALF_HOUR)} selected={selected?.ChannelId === channel.Id ? selected.Id : null} onSelect={select} />
            ))}
          </div>
        </div>
      </div>
      <ProgramLine program={selected && (guide.value?.find((one) => one.Id === selected.Id) ?? selected)} now={now} takesFocus={hasKeyboard} onClose={close} onRoom={setRoom} />
    </div>
  )
}

interface GuideLineProps { channel: Item; slots?: Slot[]; top: number; edge: number; start: number; now: number; /** The part of the day that's near. */ from: number; to: number; selected: string | null; onSelect: (program: Item, byKeyboard: boolean) => void }
function GuideLine({ channel, slots, top, edge, start, now, from, to, selected, onSelect }: GuideLineProps) {
  // Lines come and go while the guide scrolls, and those that stay needn't be looked at again.
  const cells = useMemo(() => slots?.filter((one) => one.to > from && one.from < to).map((slot) => {
    const left = Math.max(0, across(start, slot.from)), right = Math.min(HOURS * HOUR, across(start, slot.to)), isOn = slot.from <= now && slot.to > now
    return <GuideCell key={slot.program.Id} slot={slot} left={edge + left} width={Math.max(8, right - left - 4)} elapsed={isOn ? Math.max(0, across(start, now) - left) : null} isSelected={selected === slot.program.Id} onSelect={onSelect} />
  }), [slots, edge, start, now, from, to, selected])
  return <div class="guide-line" role="group" aria-label={title(channel)} style={{ top }}><ChannelName channel={channel} />{cells}</div>
}

function ChannelName({ channel }: { channel: Item }) {
  const owner = client.value, art = owner && channel.ImageTags?.Primary ? poster(channel, owner, 240)?.url : null
  const { swallow, ...holds } = useItemMenu((x, y) => openItemMenu(channel, x, y, { canSelect: false }))
  return (
    <button type="button" class="guide-channel" aria-label={`Play ${title(channel)}`} {...holds} onClick={() => { if (!swallow()) play(channel) }}>
      <span class="guide-logo">{art ? <Picture url={art} fit="contain" /> : <b>{channel.Number ?? channel.ChannelNumber}</b>}<Icon name="play" size={24} /></span>
      <span class="guide-name">{title(channel)}</span>
    </button>
  )
}

function GuideCell({ slot: { program, from, to }, left, width, elapsed, isSelected, onSelect }: { slot: Slot; left: number; width: number; /** The width that has already been shown, while it's on. */ elapsed: number | null; isSelected: boolean; onSelect: GuideLineProps['onSelect'] }) {
  const { swallow, ...holds } = useItemMenu((x, y) => openAt(x, y, [partOf(recordActions(program))], title(program))), begins = time(new Date(from))
  return (
    <button
      type="button" class={`guide-cell appears ${elapsed != null ? 'on' : ''}`} data-id={program.Id} aria-pressed={isSelected} aria-label={[title(program), program.EpisodeTitle, `${begins} to ${time(new Date(to))}`, program.TimerId && 'Set to record'].filter(Boolean).join(', ')}
      style={{ left, width, backgroundSize: `${elapsed ?? 0}px 100%` }} {...holds} onClick={(event) => { if (!swallow()) onSelect(program, event.detail === 0) }}
    >
      {/* The name of a long program stays in view for as long as any of it does. A few minutes have no room for one. */}
      {width >= 40 && <span class="guide-what"><b>{program.TimerId && <i />}<span>{title(program)}</span></b><span>{program.EpisodeTitle ?? begins}</span></span>}
    </button>
  )
}

interface ProgramLineProps { program: Item | null; now: number; /** Whether it was opened with the keyboard, which then goes on in here. */ takesFocus: { current: boolean }; onClose: (returnsFocus: boolean) => void; /** Told how much of the guide it covers. */ onRoom: (height: number) => void }
/** The chosen program, along the bottom of the guide. */
function ProgramLine({ program, now, takesFocus, onClose, onRoom }: ProgramLineProps) {
  const { isThere, isShown } = usePresence(!!program), kept = useRef(program), box = useRef<HTMLDivElement>(null), [full, setFull] = useState<Item | null>(null), isActive = useIsActive()
  if (program) kept.current = program
  const shown = kept.current, close = () => onClose(!!box.current?.contains(document.activeElement)), latest = useRef(close)
  latest.current = close
  useEffect(() => {
    if (!program) return
    let isOver = false
    client.value?.item(program.Id).then((found) => { if (!isOver) setFull(found) }, () => {})
    if (takesFocus.current) box.current?.querySelector('button')?.focus({ preventScroll: true })
    return () => { isOver = true }
  }, [program?.Id])
  useLayoutEffect(() => {
    if (!program) return onRoom(0)
    const watcher = new ResizeObserver(() => onRoom(box.current?.offsetHeight ?? 0))
    watcher.observe(box.current!)
    return () => watcher.disconnect()
  }, [!program])
  useEffect(() => {
    if (!program || !isActive) return
    // It lies over the page, so it goes before Escape leads back from the page.
    const press = (event: KeyboardEvent) => { if (event.key !== 'Escape' || menu.peek() || notice.peek()?.answers.length || notice.peek()?.placeholder || selection.peek().length) return; event.preventDefault(); latest.current() }
    addEventListener('keydown', press, true)
    return () => removeEventListener('keydown', press, true)
  }, [!program, isActive])
  if (!isThere || !shown) return null
  const { isCompact } = metrics.value, begins = programStart(shown), ends = programEnd(shown), isOn = !!begins && !!ends && begins.getTime() <= now && ends.getTime() > now
  const { TimerId: timer, SeriesTimerId: series } = shown, then = (run: () => void) => () => { run(); close() }
  return (
    <div class={`program-line ${isShown ? 'shown' : ''}`} ref={box} role="region" aria-label={title(shown)} inert={!program}>
      <div class="program-words">
        <h2 class="row-title">{title(shown)}</h2>
        <p class="one-line">{[shown.EpisodeTitle, shown.ChannelName, `${begins ? time(begins) : ''} to ${ends ? time(ends) : ''}`].filter(Boolean).join(' · ')}</p>
        {/* What it says about the last one keeps its room until the next one is in. */}
        <div class={`program-about ${full?.Overview ? 'there' : ''} ${full?.Id === shown.Id ? 'shown' : ''}`}><p>{full?.Overview}</p></div>
      </div>
      <div class="program-actions">
        <TextOption title={timer ? "Don't record" : 'Record'} onClick={then(() => (timer ? cancelRecording(shown) : record(shown)))} />
        {shown.IsSeries && <TextOption title={series ? 'Stop series' : 'Record series'} onClick={then(() => (series ? cancelRecording(shown, true) : record(shown, true)))} />}
        <IconButton icon="close" label="Close" size={19} onClick={close} />
      </div>
      {isOn && <SolidButton title="Watch" icon="play" isWide={isCompact} onClick={() => { if (shown.ChannelId) play({ Id: shown.ChannelId, Name: shown.ChannelName, Type: 'TvChannel' }) }} />}
    </div>
  )
}
