import { useState } from 'preact/hooks'
import { length, longDate } from '../api/format'
import { date, episodeCode, formatBadges, isBook, runtime, yearLine } from '../api/item'
import { imdbRating, isIMDbId, ratings, type Ratings } from '../api/ratings'
import type { Item } from '../api/types'
import { player } from '../player/external'
import { devices } from '../state/devices'
import { downloadFor } from '../state/downloads'
import { useLoaded } from '../state/pages'
import { pathFor } from '../api/listing'
import { seerrGet, seerrUser } from '../state/seerr'
import { metrics } from './metrics'
import '../styles/title.css'

export function facts(item: Item, seasons?: number, compact = false): string[] {
  const list: (string | null | undefined | false)[] = []
  if (item.Type === 'Episode') {
    const when = date(item.PremiereDate)
    list.push(episodeCode(item), when && (compact ? when.toLocaleDateString([], { timeZone: 'UTC' }) : longDate(when)))
  } else list.push(yearLine(item))
  const isShow = item.Type === 'Series', count = item.Seerr ? item.ChildCount : seasons
  if (isShow && count && count > 1) list.push(`${count} seasons`)
  if (!isShow && !isBook(item) && runtime(item) > 0) list.push(length(runtime(item)))
  list.push(item.OfficialRating)
  if (item.Seerr && (item.CommunityRating ?? 0) > 0) list.push(item.CommunityRating!.toFixed(1))
  return list.filter((one): one is string => !!one)
}

function RatingLine({ critics, audience, imdb, waiting }: Ratings & { waiting: boolean }) {
  if (critics == null && audience == null && imdb == null) return <span>{waiting ? 'Loading ratings…' : 'No ratings yet'}</span>
  return <>
    {critics != null && <span><img alt="Tomatometer" src="/bloom/tomato.svg" />{critics}%</span>}
    {audience != null && <span><img alt="Popcornmeter" src="/bloom/popcorn.svg" />{audience}%</span>}
    {imdb != null && <span><b class="format imdb">IMDb</b>{imdb.toFixed(1)}</span>}
  </>
}

async function withinFiveSeconds<T>(signal: AbortSignal, run: (signal: AbortSignal) => Promise<T>): Promise<T> {
  const stop = new AbortController(), abort = () => stop.abort(), timer = setTimeout(abort, 5000)
  signal.addEventListener('abort', abort)
  try { return await run(stop.signal) }
  finally { clearTimeout(timer); signal.removeEventListener('abort', abort) }
}

export function TitleFacts({ item, target = item, seasons }: { item: Item; target?: Item; seasons?: number }) {
  const [showScores, set] = useState(false)
  const local = devices.target.value || player.value !== 'Bloom' ? null : downloadFor(target)
  const info = facts(item, seasons, metrics.value.isCompact), badges = formatBadges(target, local?.complete ? local.source : undefined)
  const isShow = item.Type === 'Series', canRate = isShow || item.Type === 'Movie'
  const path = canRate && seerrUser.value ? pathFor(item) : null
  const imdb = item.ProviderIds?.Imdb ?? item.Seerr?.externalIds?.imdbId, id = isIMDbId(imdb) ? imdb : undefined
  const scores = useLoaded(path ? {
    key: 'ratings' + path,
    fetch: (_, signal) => withinFiveSeconds(signal, (stop) => ratings(path, (url) => seerrGet(url, undefined, 'GET', undefined, stop))),
  } : null, { age: 3600 })
  const waiting = !!path && !scores.value && !scores.failure
  const needsScore = canRate && showScores && (isShow || !waiting) && !scores.value?.imdb && !!id
  const extra = useLoaded(needsScore ? {
    key: 'imdb/' + id, fetch: (_, signal) => withinFiveSeconds(signal, (stop) => imdbRating(id, isShow, stop)),
  } : null, { age: 3600 })
  const label = [...info, ...badges.map((one) => one === 'DV' ? 'Dolby Vision' : one)].join(', ')
  const details = <>{info.map((one, i) => <span key={i}>{one}</span>)}{!!badges.length && <span>{badges.map((one) => <b class="format" key={one} aria-label={one === 'DV' ? 'Dolby Vision' : undefined}>{one}</b>)}</span>}</>
  if (!canRate || (!path && !id) || (!info.length && !badges.length)) return <div class="facts">{details}</div>
  return (
    <button class="facts" type="button" title={showScores ? 'Show details' : 'Show ratings'} aria-label={showScores ? undefined : label} aria-pressed={showScores} onClick={() => set(!showScores)}>
      {showScores ? <RatingLine {...scores.value} imdb={scores.value?.imdb ?? extra.value} waiting={waiting || needsScore && !extra.value && !extra.failure} /> : details}
    </button>
  )
}
