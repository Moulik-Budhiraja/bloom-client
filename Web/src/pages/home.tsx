import { useEffect, useState } from 'preact/hooks'
import type { Client } from '../api/client'
import { artistLine, episodeCode, isBook, isVideo, runtime, stillOn, subtitle, title, yearLine } from '../api/item'
import { left } from '../api/format'
import { TICKS, type Item } from '../api/types'
import { downloads } from '../state/downloads'
import { dataOf, go, isShown, knowsLibraries, libraryChanged, newestFirst, place, play, settle, user, visibleLibraries, withdrawing, type Action } from '../state/app'
import { keyFor, store, useIsActive, useLoaded } from '../state/pages'
import { settings, type HomeSection } from '../state/preferences'
import { hashOf } from '../state/router'
import { ahead, placesOf } from '../ui/ahead'
import { pixels, shapeOf } from '../ui/art'
import type { CardProps } from '../ui/card'
import { cardWidth, metrics } from '../ui/metrics'
import { EmptyMessage, TextOption } from '../ui/pieces'
import { Row, RowLink } from '../ui/rows'
import { PageScroll } from '../ui/scroll'

interface Shelf { library: Item; items: Item[] }
interface HomeData { resume: Item[]; next: Item[]; listen: Item[]; latest: Shelf[]; recording: Item[]; onNow: Item[] }

/** A film or episode to carry on with. The picture plays it and the name opens it. */
export const watch = (item: Item, width: number, extra?: Action[]): CardProps => ({ item, shape: 'wide', width, title: item.Type === 'Episode' ? item.SeriesName ?? title(item) : title(item), subtitle: watchLine(item), plays: true, extra })
function watchLine(item: Item): string {
  const parts = item.Type === 'Episode' ? [episodeCode(item), item.Name] : [], ticks = dataOf(item)?.PlaybackPositionTicks ?? 0
  if (ticks > 0 && runtime(item) > 0) parts.push(left(runtime(item) - ticks / TICKS)); else if (item.Type !== 'Episode') parts.push(yearLine(item))
  return parts.filter(Boolean).join(' · ')
}

/** "9 unwatched" for shows, and the year for everything else. */
export function latestLine(item: Item): string {
  const count = item.UserData?.UnplayedItemCount, unwatched = count ? `${count} unwatched` : null
  if (item.Type === 'Season' && item.SeriesName) return [title(item), unwatched].filter(Boolean).join(' · ')
  if (item.Type === 'Series' && unwatched) return unwatched
  if (isBook(item)) return item.AlbumArtist ?? item.People?.[0]?.Name ?? (artistLine(item) || yearLine(item)) ?? ''
  return subtitle(item)
}

/** The server can list a title once for each of its files that was started, and again for the title itself. The one with the progress is the one to carry on. */
export function withoutVersions(items: Item[]): Item[] {
  const best = new Map<string, Item>()
  const keyOf = (item: Item) => (item.Type !== 'Episode' ? [item.Type, title(item), item.ProductionYear ?? 0] : item.IndexNumber == null ? [item.Id] : [item.SeriesId ?? item.SeriesName ?? item.Id, item.ParentIndexNumber ?? -1, item.IndexNumber]).join('/')
  for (const item of items) {
    const key = keyOf(item), other = best.get(key)
    if (!other || (!other.UserData?.PlaybackPositionTicks && item.UserData?.PlaybackPositionTicks)) best.set(key, item)
  }
  return [...best.values()]
}

// Something to watch comes before things to read or hear.
const ORDER: Record<string, number> = { movies: 0, tvshows: 1, homevideos: 3, music: 4, musicvideos: 5, books: 6 }
/** Keep each row's last good answer independently. A slow library needn't hold up Continue watching. */
export async function loadHome(from: Client, before?: HomeData, show?: (data: HomeData) => void): Promise<HomeData> {
  const { homeSections, nextUpDays, nextUpRewatching } = settings.peek(), has = (one: HomeSection) => homeSections.includes(one), libraries = visibleLibraries.peek(), excluded = user.peek()?.Configuration?.LatestItemsExcludes ?? []
  const hasLive = libraries.some((one) => one.CollectionType === 'livetv')
  const data: HomeData = { resume: [], next: [], listen: [], recording: [], onNow: [], latest: [] }
  const arranged = () => {
    const seen = new Set(data.resume.map((one) => one.Id))
    return { ...data, next: data.next.filter((one) => !seen.has(one.Id)), latest: data.latest.filter((one) => one.items.length).map((one) => ({ ...one })) }
  }
  const jobs: Promise<void>[] = []
  let timer = 0, failure: Error | undefined
  function ask(request: Promise<Item[]>, update: (items: Item[]) => void) {
    jobs.push(request.then((items) => {
      update(items)
      if (show && !timer) timer = window.setTimeout(() => { timer = 0; show(arranged()) }, 400)
    }, (error) => { failure = error }))
  }
  if (has('continueWatching')) {
    data.resume = before?.resume ?? []
    data.next = before?.next ?? []
    ask(from.resume(), (items) => { data.resume = withoutVersions(items) })
    ask(from.nextUp({ days: nextUpDays, rewatching: nextUpRewatching }), (items) => { data.next = items })
  }
  if (has('resumeAudio')) {
    data.listen = before?.listen ?? []
    ask(from.resume('Audio'), (items) => { data.listen = items })
  }
  if (has('recordings') && hasLive) ask(from.recordings(true), (items) => { data.recording = items })
  if (has('liveTV') && hasLive) {
    data.onNow = stillOn(before?.onNow ?? [])
    ask(from.programs({ isAiring: true }), (items) => { data.onNow = items })
  }
  if (has('latest')) {
    const wanted = libraries.filter((one) => !excluded.includes(one.Id) && !['livetv', 'boxsets', 'playlists', 'folders'].includes(one.CollectionType ?? ''))
    wanted.sort((a, b) => (ORDER[a.CollectionType ?? ''] ?? 2) - (ORDER[b.CollectionType ?? ''] ?? 2))
    for (const library of wanted) {
      const shelf = { library, items: before?.latest.find((one) => one.library.Id === library.Id)?.items ?? [] }
      data.latest.push(shelf)
      ask(from.latest(library), (items) => { shelf.items = items })
    }
  }
  try { await Promise.all(jobs) } finally { clearTimeout(timer) }
  const made = arranged()
  if (failure && !Object.values(made).some((row) => row.length)) throw failure
  return made
}

export function HomePage() {
  const { wide, still, square, isCompact } = metrics.value, { homeSections, nextUpDays, nextUpRewatching } = settings.value
  const [early, setEarly] = useState<{ data: HomeData; signal: AbortSignal }>()
  const { value: loaded, failure } = useLoaded<HomeData>({
    key: 'home', fetch: async (from, signal) => {
      const made = await loadHome(from, store.get<HomeData>(keyFor('home')), (data) => {
        if (!signal.aborted && Object.values(data).some((row) => row.length)) setEarly({ data, signal })
      })
      if (!signal.aborted) {
        setEarly(undefined)
        settle('Continue watching', made.resume); settle('Next up', made.next); settle('Continue listening', made.listen)
      }
      return made
    },
  }, { age: 20, every: visibleLibraries.value.some((one) => one.CollectionType === 'livetv') ? 60 : 300, waits: !knowsLibraries.value, depends: JSON.stringify([visibleLibraries.value.map((one) => one.Id), homeSections, nextUpDays, nextUpRewatching, user.value?.Configuration?.LatestItemsExcludes ?? []]) })
  // A failed load has already tried each saved row. Don't bring back an excluded library or an expired broadcast.
  const value = early && !early.signal.aborted ? early.data : failure ? undefined : loaded
  const rows = value ? homeSections.flatMap((section) => {
    switch (section) {
      case 'continueWatching': {
        const resume = value.resume.filter((item) => isShown(item, 'Continue watching')), next = value.next.filter((item) => isShown(item, 'Next up'))
        return [
          resume.length > 0 && <Row key="resume" title="Continue watching" items={resume} width={wide} card={(item) => watch(item, wide, withdrawing(item, 'Continue watching'))} />,
          next.length > 0 && <Row key="next" title="Next up" items={next} width={still} card={(item) => watch(item, still, withdrawing(item, 'Next up'))} />,
        ]
      }
      case 'latest': return value.latest.map(({ library, items }) => {
        const shape = shapeOf(items[0]), width = cardWidth(shape), show = () => { newestFirst.value = library.Id; go(place(library)) }
        return <Row key={`latest/${library.Id}`} title={<RowLink text={`Recently added in ${title(library)}`} href={hashOf(place(library))} onClick={show} />} items={items} width={width} card={(item) => ({ item, shape, width, subtitle: latestLine(item) })} />
      })
      case 'recordings': return value.recording.length > 0 && <Row key="recording" title="Recording now" items={value.recording} width={still} card={(item) => ({ item, shape: 'wide', width: still, plays: true })} />
      case 'liveTV': return value.onNow.length > 0 && <Row key="now" title="On now" items={value.onNow} width={still} card={(item) => ({ item, shape: 'wide', width: still, subtitle: item.ChannelName, plays: true, action: () => { if (item.ChannelId) play({ Id: item.ChannelId, Name: item.ChannelName, Type: 'TvChannel' }) } })} />
      case 'resumeAudio': {
        const listen = value.listen.filter((item) => isShown(item, 'Continue listening'))
        return listen.length > 0 && <Row key="listen" title="Continue listening" items={listen} width={square} card={(item) => ({ item, shape: 'square', width: square, plays: true, extra: withdrawing(item, 'Continue listening') })} />
      }
      default: return null
    }
  }).filter(Boolean) : []
  const isActive = useIsActive(), likely = (row: 'Continue watching' | 'Next up', items: Item[] = []) => (homeSections.includes('continueWatching') ? items.filter((one) => isShown(one, row)).slice(0, 3) : []), offered = [...likely('Continue watching', value?.resume), ...likely('Next up', value?.next)].filter(isVideo)
  if (!offered.length && homeSections.includes('latest') && value) offered.push(...value.latest.flatMap((row) => row.items).filter(isVideo).slice(0, 3))
  useEffect(() => { ahead.offer(isActive ? offered : []) }, [isActive, placesOf(offered)])
  useEffect(() => () => ahead.offer([]), [])
  // What's further along the rows. What's in them opens as fast as what's on the screen.
  useEffect(() => {
    if (!isActive || !value) return
    ahead.further(value.resume, 'wide', pixels(wide), true)
    ahead.further(value.next, 'wide', pixels(still), true)
    for (const { items } of value.latest) { const shape = shapeOf(items[0]); ahead.further(items, shape, pixels(cardWidth(shape)), true) }
  }, [isActive, value])
  return (
    <PageScroll>
      {!isCompact && <h1 class="unseen">Home</h1>}
      <div class="stack">
        {rows.length ? rows : failure ? <div class="inset-x">
          <EmptyMessage text={failure} button="Try again" onClick={libraryChanged} />
          {!!downloads.value.length && <TextOption title="Open downloads" isOn onClick={() => go({ page: 'downloads' })} />}
        </div> : value && <div class="inset-x"><EmptyMessage text="This server has nothing to watch yet." /></div>}
      </div>
    </PageScroll>
  )
}
