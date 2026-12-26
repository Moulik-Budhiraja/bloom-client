import { useEffect } from 'preact/hooks'
import type { Client } from '../api/client'
import { episodeCode, isBook, runtime, subtitle, title, yearLine } from '../api/item'
import { left } from '../api/format'
import { TICKS, type Item } from '../api/types'
import { artistLine } from '../api/item'
import { dataOf, go, isShown, knowsLibraries, libraryChanged, newestFirst, place, play, settle, user, visibleLibraries, withdrawing, type Action } from '../state/app'
import { useIsActive, useLoaded } from '../state/pages'
import { settings, type HomeSection } from '../state/preferences'
import { hashOf } from '../state/router'
import { ahead, placesOf } from '../ui/ahead'
import { pixels, shapeOf } from '../ui/art'
import type { CardProps } from '../ui/card'
import { cardWidth, metrics } from '../ui/metrics'
import { EmptyMessage } from '../ui/pieces'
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
async function shelves(libraries: Item[], from: Client): Promise<Shelf[]> {
  const wanted = libraries.filter((one) => !['livetv', 'boxsets', 'playlists', 'folders'].includes(one.CollectionType ?? '')).map((library, i) => ({ library, rank: (ORDER[library.CollectionType ?? ''] ?? 2) * 1000 + i })).sort((a, b) => a.rank - b.rank)
  const found = await Promise.all(wanted.map(async ({ library }) => ({ library, items: await from.latest(library).catch(() => []) })))
  return found.filter((one) => one.items.length)
}

async function load(from: Client): Promise<HomeData> {
  const { homeSections, nextUpDays, nextUpRewatching } = settings.peek(), has = (one: HomeSection) => homeSections.includes(one), libraries = visibleLibraries.peek(), excluded = user.peek()?.Configuration?.LatestItemsExcludes ?? []
  const hasLive = libraries.some((one) => one.CollectionType === 'livetv'), isWatching = has('continueWatching'), quiet = (asked: Promise<Item[]>) => asked.catch(() => [])
  const [resume, next, listen, recording, onNow, latest] = await Promise.all([
    isWatching ? from.resume() : [], isWatching ? from.nextUp({ days: nextUpDays, rewatching: nextUpRewatching }) : [], has('resumeAudio') ? quiet(from.resume('Audio')) : [],
    has('recordings') && hasLive ? quiet(from.recordings(true)) : [], has('liveTV') && hasLive ? quiet(from.programs({ isAiring: true })) : [], has('latest') ? shelves(libraries.filter((one) => !excluded.includes(one.Id)), from) : [],
  ])
  const resumed = withoutVersions(resume), seen = new Set(resumed.map((one) => one.Id))
  return { resume: resumed, next: next.filter((one) => !seen.has(one.Id)), listen, recording, onNow, latest }
}

export function HomePage() {
  const { wide, still, square, isCompact } = metrics.value, { homeSections, nextUpDays, nextUpRewatching } = settings.value
  const { value, failure } = useLoaded<HomeData>({
    key: 'home', fetch: async (from, signal) => { const made = await load(from); if (!signal.aborted) { settle('Continue watching', made.resume); settle('Next up', made.next); settle('Continue listening', made.listen) } return made },
  }, { age: 20, every: visibleLibraries.value.some((one) => one.CollectionType === 'livetv') ? 60 : 300, waits: !knowsLibraries.value, depends: JSON.stringify([visibleLibraries.value.map((one) => one.Id), homeSections, nextUpDays, nextUpRewatching, user.value?.Configuration?.LatestItemsExcludes ?? []]) })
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
  const isActive = useIsActive(), likely = (row: 'Continue watching' | 'Next up', items: Item[] = []) => (homeSections.includes('continueWatching') ? items.filter((one) => isShown(one, row)).slice(0, 3) : []), offered = [...likely('Continue watching', value?.resume), ...likely('Next up', value?.next)]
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
        {rows.length ? rows : failure ? <div class="inset-x"><EmptyMessage text={failure} button="Try again" onClick={libraryChanged} /></div> : value && <div class="inset-x"><EmptyMessage text="This server has nothing to watch yet." /></div>}
      </div>
    </PageScroll>
  )
}
