import { useContext, useEffect, useLayoutEffect, useMemo, useRef, useState } from 'preact/hooks'
import type { Query } from '../api/client'
import { title } from '../api/item'
import type { Filters, Item } from '../api/types'
import { accountKey, client, current } from '../state/accounts'
import { libraries, libraryChanged, newestFirst, playFrom, showsBack } from '../state/app'
import { fetchLetters, fetchLibrary, isByFolder, kindOf, lettersIn, listKey, MUSIC_TABS, queryKey, savedQuery, saveTab, shapeIn, shuffleAgain, sortsFor, typesOf, usualOptions, whileBrowsing, type Letter, type LibraryQuery, type MusicTab } from '../state/library'
import { PagedItems, USUAL } from '../state/paged'
import { keyFor, revision, store, useIsActive, useLoaded, usePageTitle } from '../state/pages'
import { filterCount, libraryOptions, saveLibraryOptions, SORTS, withoutFilters, type LibraryOptions } from '../state/preferences'
import { lookUp, memoryOf, remember } from '../state/router'
import { ahead } from '../ui/ahead'
import { pixels, shapeOf } from '../ui/art'
import { useUnfolded } from '../ui/keys'
import { cardWidth, metrics } from '../ui/metrics'
import { Choices, EmptyMessage, FadingLine, LabelledRow, Lines, PageTitle, TextOption } from '../ui/pieces'
import { CardGrid } from '../ui/rows'
import { KeyContext, PageScroll } from '../ui/scroll'
import { SongList } from '../ui/songs'

/** An item that a page is about, when nothing but its ID is known. */
function useItem(id: string): { item?: Item; failure: string | null } {
  const known = libraries.value.find((one) => one.Id === id) ?? lookUp(id), { value, failure } = useLoaded<Item>(known?.Name ? null : { key: `item/${id}`, fetch: (from) => from.item(id) })
  return { item: known?.Name ? known : value, failure }
}
export function LibraryPage({ id }: { id: string }) {
  const { item: library, failure } = useItem(id)
  return library ? <Library key={id} library={library} /> : <NotThere failure={failure} />
}
/** Stands in for a page that couldn't be fetched. */
export const NotThere = ({ failure }: { failure: string | null }) => (failure ? <PageScroll><div class="inset-x"><EmptyMessage text={failure} button="Try again" onClick={libraryChanged} /></div></PageScroll> : null)
/** Everything of one genre or from one studio. */
export function GenrePage({ id, library }: { id: string; library?: string }) {
  const { item: genre, failure } = useItem(id), isMusic = genre?.Type === 'MusicGenre'
  const fixed = useMemo((): Query => ({ [genre?.Type === 'Studio' ? 'studioIds' : 'genreIds']: id, parentId: library, recursive: true, includeItemTypes: isMusic ? 'MusicAlbum' : 'Movie,Series' }), [id, library, genre?.Type, isMusic])
  return genre ? <Library library={{ Id: id, Name: title(genre), Type: genre.Type, CollectionType: 'favorites' }} fixed={fixed} /> : <NotThere failure={failure} />
}

function Library({ library, fixed }: { library: Item; fixed?: Query }) {
  const owner = client.value, isActive = useIsActive(), all = metrics.value, { isCompact } = all, kind = kindOf(library), isMusic = kind === 'music', account = accountKey(current.value)
  const saved = `${account}/${fixed ? 'genre' : library.Id}`, passing = useRef(false)
  const newest = (): LibraryOptions => ({ ...usualOptions(library), sort: 'added', descending: true })
  const [initial] = useState(() => savedQuery(library, account))
  const [options, set] = useState<LibraryOptions>(() => fixed ? libraryOptions(saved) ?? usualOptions(library) : newestFirst.peek() === library.Id ? newest() : initial.options)
  const page = useContext(KeyContext), [tab, setTab] = useState<MusicTab>(() => MUSIC_TABS.find((one) => one === memoryOf(page).tab) ?? initial.tab), [filters, setFilters] = useState<Filters>(), [showsFilters, setShowsFilters] = useState(false), [letters, setLetters] = useState<Letter[]>([]), [goTo, setGoTo] = useState({ index: 0, asked: 0 })
  const list = useMemo(() => new PagedItems(listKey({ library, options, fixed, tab })), []), count = list.count.value, items = list.items.value, failure = list.failure.value, now = revision.value
  usePageTitle(title(library))
  useUnfolded(showsFilters, () => setShowsFilters(false))

  // The order it's opened in from the home page only becomes the library's own once something is changed.
  const wanted = newestFirst.value
  useLayoutEffect(() => { if (fixed || !isActive || wanted !== library.Id) return; newestFirst.value = null; passing.current = true; set(newest()) }, [wanted, isActive])
  const change = (next: LibraryOptions) => { passing.current = false; if (next.sort === 'random') shuffleAgain(); set(next); saveLibraryOptions(saved, next) }

  const query: LibraryQuery = { library, options, fixed, tab }, key = queryKey(query), isFlat = isMusic && (tab === 'Genres' || tab === 'Songs')
  const showsLetters = options.sort === 'name' && !options.descending && (count ?? 0) > 60 && (isCompact || all.height > 560) && !isFlat
  useEffect(() => {
    if (!owner || !isActive || wanted === library.Id && !fixed) return
    const stop = new AbortController()
    list.reset(listKey(query), (start, limit) => whileBrowsing(() => fetchLibrary(query, owner, start, limit), stop.signal)).then(() => {
      if (!stop.signal.aborted && !ahead.mayCost && !list.failure.value) list.needRest(() => stop.signal.aborted || ahead.mayCost)
    })
    return () => stop.abort()
  }, [listKey(query), now, isActive, owner, wanted])
  // Covers further down are fetched as long as nothing else is going on, so that scrolling doesn't catch up with them.
  const isAll = list.isFor(listKey(query)) && list.isWhole && (count ?? 0) > 0
  useEffect(() => { if (isActive && isAll && !isFlat && count! <= 1000) ahead.further(list.loaded, shapeIn(query) ?? shapeOf(items[0]), pixels(all.poster)) }, [isActive, isAll, listKey(query)])
  useEffect(() => {
    if (!showsLetters || !owner || !isActive || !count) return
    const name = keyFor(`letters/${key}`), known = store.get<Letter[]>(name), own = isAll && count <= USUAL ? lettersIn(list.loaded, isByFolder(query)) : null
    if (own) { store.set(name, own); return setLetters(own) }
    setLetters(known ?? [])
    // A list of a usual length is about to be here as a whole, and then there's nothing to ask.
    if ((count <= USUAL && !isAll && !ahead.mayCost) || (known && store.age(name) < 600)) return
    const stop = new AbortController()
    fetchLetters(query, owner, count, (some) => {
      if (!stop.signal.aborted && !known) setLetters(some)
    }, stop.signal).then((found) => { if (!stop.signal.aborted) { store.set(name, found); setLetters(found) } }, () => {})
    return () => stop.abort()
  }, [showsLetters, key, count, isActive, isAll, now, owner, isAll && count! <= USUAL ? items : null])
  const types = typesOf(library, tab)
  useEffect(() => {
    if (!isActive || !owner || !showsFilters) return
    let stopped = false
    owner.filters(fixed ? undefined : library.Id, types).then((result) => { if (!stopped) setFilters(result) }, () => {})
    return () => { stopped = true }
  }, [showsFilters, types, owner, isActive])

  const chosen = filterCount(options), hasTitle = !isCompact || showsBack.value, toggle = () => setShowsFilters(!showsFilters)
  const tabs = isMusic && <Choices options={MUSIC_TABS.map((one) => [one, one] as const)} value={tab} onChange={(next) => { setTab(next); if (next === 'Genres') setShowsFilters(false); saveTab(saved, next); remember(page, { tab: next }) }} size={isCompact ? undefined : all.nav} isTabs label="Music" />
  const top = (
    <div class="library-top">
      {isCompact && hasTitle && <PageTitle text={title(library)} />}
      {isCompact && tabs && <div class="music-tabs">{tabs}</div>}
      <div class="library-line">
        {!isCompact && <PageTitle text={title(library)} />}
        {count != null && count > 0 && (!isMusic || isCompact) && <span class="amount">{count.toLocaleString()}</span>}
        {!isCompact && tabs}
        {!(isMusic && tab === 'Genres') && (
          <div class="tools">
            <TextOption title={SORTS[options.sort][1]} label={`Sort: ${SORTS[options.sort][1]}`} size={all.nav} onClick={toggle} />
            <TextOption title={chosen ? `Filters, ${chosen}` : 'Filter'} isOn={showsFilters || chosen > 0} size={all.nav} onClick={toggle} />
          </div>
        )}
      </div>
      {showsFilters && <FilterPanel options={options} onChange={change} filters={filters} kind={kind} />}
      {count === 0 ? <EmptyMessage text={chosen ? 'Nothing matches those filters.' : "There's nothing here yet."} button={chosen ? 'Clear filters' : undefined} onClick={() => change(withoutFilters(options))} />
        : count == null && failure && <EmptyMessage text={failure} button="Try again" onClick={libraryChanged} />}
    </div>
  )
  const near = (from: number, to: number) => list.see(from, to), shape = shapeIn(query) ?? (items[0] ? shapeOf(items[0]) : 'poster')
  return (
    <>
      <PageScroll>
        <div class="inset-x">
          {top}
          {isMusic && tab === 'Songs'
            ? count != null && <SongList count={count} item={(i) => items[i]} onRange={near} onPlay={(i) => { playFrom(items[i], list) }} />
            // Empty places until it's known how many there are.
            : <CardGrid
                key={tab} count={count ?? (failure ? 0 : 24)} width={cardWidth(shape)} shape={shape} onRange={near} goTo={goTo}
                card={(i) => { const item = items[i]; return item ? { item, shape, plays: item.Type === 'MusicVideo' || item.Type === 'Video', list } : null }}
              />}
        </div>
      </PageScroll>
      {showsLetters && letters.length > 4 && !(isCompact && showsFilters) && <Letters letters={letters} onPick={(index) => { list.need(index); setGoTo((old) => ({ index, asked: old.asked + 1 })) }} />}
    </>
  )
}

/** A to Z down the edge of a long list. Sliding a finger along them goes through them. */
function Letters({ letters, onPick }: { letters: Letter[]; onPick: (index: number) => void }) {
  const box = useRef<HTMLDivElement>(null), [at, setAt] = useState<string | null>(null)
  const slide = (y: number) => {
    const { top, height } = box.current!.getBoundingClientRect(), one = letters[Math.min(letters.length - 1, Math.max(0, Math.floor((y - top) / height * letters.length)))]
    if (one.letter === at) return
    setAt(one.letter)
    navigator.vibrate?.(4)
    onPick(one.index)
  }
  return (
    <nav class="letters" aria-label="Letters">
      <div ref={box} onTouchMove={(event) => slide(event.touches[0].clientY)} onTouchEnd={() => setAt(null)}>
        {letters.map((one) => <button type="button" key={one.letter} class={at === one.letter ? 'on' : ''} onClick={() => onPick(one.index)}>{one.letter}</button>)}
      </div>
    </nav>
  )
}

function FilterPanel({ options, onChange, filters, kind }: { options: LibraryOptions; onChange: (options: LibraryOptions) => void; filters?: Filters; kind: string }) {
  const edit = (part: Partial<LibraryOptions>) => onChange({ ...options, ...part })
  const line = (name: string, options: preact.ComponentChildren) => <LabelledRow title={name}><FadingLine>{options}</FadingLine></LabelledRow>
  const flag = (name: string, key: 'unplayed' | 'played' | 'resumable' | 'favorite' | 'only4K' | 'hasSubtitles', other?: 'played' | 'unplayed') => <TextOption title={name} isOn={!!options[key]} onClick={() => edit({ [key]: !options[key], ...(other ? { [other]: false } : {}) })} />
  const choices = <T extends string | number>(name: string, values: T[] | undefined, key: 'genres' | 'ratings' | 'years' | 'tags') => {
    const chosen = options[key] as T[]
    return !!values?.length && line(name, values.map((one) => <TextOption key={String(one)} title={String(one)} isOn={chosen.includes(one)} onClick={() => edit({ [key]: chosen.includes(one) ? chosen.filter((x) => x !== one) : [...chosen, one] })} />))
  }
  const years = filters?.Years ?? []
  return (
    <div class="filter-panel">
      <Lines>
        {line('Sort', (
          <>
            {sortsFor(kind).map((sort) => <TextOption key={sort} title={SORTS[sort][1]} isOn={options.sort === sort} onClick={() => edit(options.sort === sort ? { descending: !options.descending } : { sort, descending: SORTS[sort][2] })} />)}
            <span class="direction"><TextOption title={options.descending ? 'Descending' : 'Ascending'} isOn onClick={() => edit({ descending: !options.descending })} /></span>
          </>
        ))}
        {line('Show', (
          <>
            {flag('Unwatched', 'unplayed', 'played')}{flag('Watched', 'played', 'unplayed')}{flag('In progress', 'resumable')}{flag('Favorites', 'favorite')}
            {kind === 'movies' && flag('4K', 'only4K')}{(kind === 'movies' || kind === 'tvshows') && flag('Has subtitles', 'hasSubtitles')}
          </>
        ))}
        {choices('Genre', filters?.Genres, 'genres')}
        {choices('Age rating', filters?.OfficialRatings, 'ratings')}
        {years.length > 1 && choices('Year', [...years].sort((a, b) => b - a), 'years')}
        {choices('Tag', filters?.Tags, 'tags')}
        {filterCount(options) > 0 && <><div class="label" /><div class="content"><TextOption title="Clear filters" isOn onClick={() => onChange(withoutFilters(options))} /></div></>}
      </Lines>
    </div>
  )
}
