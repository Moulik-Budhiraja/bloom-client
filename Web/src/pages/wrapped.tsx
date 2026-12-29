import { useEffect, useState } from 'preact/hooks'
import { length } from '../api/format'
import { runtime, title } from '../api/item'
import type { Item } from '../api/types'
import { client, current } from '../state/accounts'
import { open } from '../state/app'
import { returns, revision, useIsActive, usePageTitle } from '../state/pages'
import { loadWrapped, type WrappedYear } from '../state/wrapped'
import { pixels, poster } from '../ui/art'
import { Cover } from '../ui/picture'
import { EmptyMessage, PageTitle, RowTitle, Spinner } from '../ui/pieces'
import { PageScroll } from '../ui/scroll'

export function WrappedPage() {
  const owner = client.value, active = useIsActive()
  const [years, setYears] = useState<WrappedYear[] | null>(), [selected, select] = useState<number>(), [retry, reload] = useState(0)
  const summary = years?.find((one) => one.year === selected) ?? years?.[0]
  usePageTitle('Wrapped')
  useEffect(() => {
    if (!active || !owner) return
    const stop = new AbortController()
    loadWrapped(owner, stop.signal).then(
      (result) => { if (!stop.signal.aborted && client.value === owner) setYears(result) },
      () => { if (!stop.signal.aborted && client.value === owner) setYears(null) },
    )
    return () => stop.abort()
  }, [owner, active, retry, returns.value, revision.value])

  return (
    <PageScroll class="inset-x">
      <div class="wrapped">
        <header>
          <PageTitle text={current.value ? `${current.value.userName}’s Wrapped` : 'Wrapped'} />
          {years && years.length > 1 ? (
            <select aria-label="Year" value={summary?.year} onChange={(e) => select(Number(e.currentTarget.value))}>
              {years.map(({ year }) => <option key={year} value={year}>{year}</option>)}
            </select>
          ) : summary && <span>{summary.year}</span>}
        </header>
        {summary ? <Summary key={summary.year} data={summary} /> : years === null
          ? <EmptyMessage text="Couldn’t load your watch history." button="Try again" onClick={() => { setYears(undefined); reload(retry + 1) }} />
          : years ? <EmptyMessage text="No watched movies or episodes with a play date yet." /> : <Spinner />}
      </div>
    </PageScroll>
  )
}

function Summary({ data }: { data: WrappedYear }) {
  const { movies, episodes, minutes, month, genre, shows, films } = data
  const covers = [0, 1, 2].flatMap((i) => [shows[i]?.item, films[i]]).filter((item) => item?.ImageTags?.Primary).slice(0, 3)
  return (
    <div class="wrapped-year appears">
      <div class="wrapped-hero">
        <div>
          {movies > 0 && <p><strong>{movies.toLocaleString()}</strong> {movies === 1 ? 'movie' : 'movies'}</p>}
          {episodes > 0 && <p><strong>{episodes.toLocaleString()}</strong> {episodes === 1 ? 'episode' : 'episodes'}</p>}
          {minutes > 0 && <div class="wrapped-runtime">{length(minutes * 60)} combined runtime</div>}
        </div>
        {covers.length > 0 && client.value && (
          <div class="wrapped-posters" aria-hidden>
            {covers.map((item) => <div key={item.Id}><Cover item={item} art={poster(item, client.value!, pixels(175))} isEager /></div>)}
          </div>
        )}
      </div>
      <dl>
        <div><dt>Busiest month</dt><dd>{month}</dd></div>
        {genre && <div><dt>Top genre</dt><dd>{genre}</dd></div>}
      </dl>
      {(shows.length > 0 || films.length > 0) && (
        <div class="wrapped-lists">
          {shows.length > 0 && <Ranking heading="Top shows" rows={shows.map(({ item, count }) => [item, count === 1 ? '1 episode' : `${count} episodes`])} />}
          {films.length > 0 && <Ranking heading="Longest movies" rows={films.map((item) => [item, length(runtime(item))])} />}
        </div>
      )}
      <footer>Each watched movie or episode counts once, in the year Jellyfin last recorded a play.</footer>
    </div>
  )
}

function Ranking({ heading, rows }: { heading: string; rows: [Item, string][] }) {
  return (
    <section>
      <RowTitle text={heading} />
      <ol>
        {rows.map(([item, detail], i) => (
          <li key={item.Id}>
            <button onClick={() => open(item)}>
              <strong>{i + 1}</strong><span>{title(item)}</span><span>{detail}</span>
            </button>
          </li>
        ))}
      </ol>
    </section>
  )
}
