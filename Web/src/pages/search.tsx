import { useContext, useEffect, useRef, useState } from 'preact/hooks'
import type { Client } from '../api/client'
import { episodeCode, isAudio, isChannel, isProgram, stillOn, title } from '../api/item'
import type { Item } from '../api/types'
import { distinct } from '../api/listing'
import { owned } from '../state/discovery'
import { connectSeerr, requestsEnabled, searchSeerr, seerrIssue, seerrUser, toggleSeerr } from '../state/seerr'
import { tasteRevision } from '../state/taste'
import { Explore } from './explore'
import { client } from '../state/accounts'
import { open, play, playAll, type Action } from '../state/app'
import { canHover } from '../state/device'
import { revision, useIsActive, useLoaded, usePageTitle } from '../state/pages'
import * as remembered from '../state/remembered'
import { suggestionsRequest, titlesRequest } from '../state/requests'
import { memoryOf, remember, topRequests } from '../state/router'
import { artOf, pixels, poster, shapeOf } from '../ui/art'
import { openItemMenu, reaching, useItemMenu } from '../ui/card'
import { Icon } from '../ui/icons'
import { openAt } from '../ui/menu'
import { cardWidth, metrics } from '../ui/metrics'
import { Cover } from '../ui/picture'
import { EmptyMessage, IconButton, RowTitle, TextOption } from '../ui/pieces'
import { programCard } from '../ui/program'
import { CardGrid, Row } from '../ui/rows'
import { KeyContext, PageScroll } from '../ui/scroll'

export interface Group { title: string; items: Item[] }
const plain = (text: string) => text.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase()
/** What matches among the titles that are already here, with the ones that start with it first. */
export function matching(term: string, titles: Item[], type?: string): Item[] {
  const wanted = plain(term), buckets: Item[][] = [[], [], []]
  const rank = (name?: string) => { const own = plain(name ?? ''), at = own.indexOf(wanted); return at < 0 ? null : at === 0 ? 0 : /[\p{L}\p{N}]/u.test(own[at - 1]) ? 2 : 1 }
  for (const item of titles) {
    if (type && item.Type !== type) continue
    const place = rank(item.Name) ?? rank(item.OriginalTitle)
    if (place != null && buckets[place].length < 24) buckets[place].push(item)
    if (buckets[0].length === 24) break
  }
  return buckets.flat().slice(0, 24)
}
export function matches(term: string, titles: Item[]): Group[] {
  return ([['Movies', 'Movie'], ['Shows', 'Series'], ['Collections', 'BoxSet']] as const).flatMap(([name, type]) => {
    const items = matching(term, titles, type)
    return items.length ? [{ title: name, items }] : []
  })
}

export function everything(term: string, titles: Item[], remote: Item[]): Group[] {
  const resolve = owned(titles), mine = matching(term, titles), groups = new Map<string, Item[]>()
  for (const item of distinct(remote)) {
    const copy = resolve(item)
    if (!copy.Seerr) { mine.push(copy); continue }
    const info = copy.Seerr
    if (!info.posterPath && !info.profilePath && plain(title(copy)) !== plain(term)) continue
    const kind = copy.Type === 'Movie' ? 'Movies' : copy.Type === 'Series' ? 'Shows' : 'People'
    if (!groups.has(kind)) groups.set(kind, [])
    groups.get(kind)!.push(copy)
  }
  return [...(mine.length ? [{ title: 'In your library', items: distinct(mine) }] : []), ...Array.from(groups, ([title, items]) => ({ title, items }))]
}

export function rememberResult(item: Item, term: string) {
  if (item.Seerr) { if (term) remembered.searched(term) }
  else if (!isProgram(item)) remembered.opened(item, term)
}

/** A group with an exact match goes first. */
export function bestFirst(groups: Group[], term: string): Group[] {
  const exact = groups.find((one) => one.items.some((item) => plain(title(item)) === plain(term)))
  return exact ? [exact, ...groups.filter((one) => one !== exact)] : groups
}
const KINDS = [['Movies', 'Movie'], ['Shows', 'Series'], ['Episodes', 'Episode'], ['Collections', 'BoxSet'], ['Videos', 'Video,MusicVideo'], ['Albums', 'MusicAlbum'], ['Songs', 'Audio'], ['Artists', ''], ['Playlists', 'Playlist'], ['Books', 'Book,AudioBook'], ['On TV', 'LiveTvProgram'], ['Channels', 'LiveTvChannel'], ['People', '']] as const
async function ask(from: Client, searchTerm: string, signal: AbortSignal): Promise<Group[]> {
  const failures: Error[] = [], found = await Promise.all(KINDS.map(async ([name, includeItemTypes]): Promise<Group> => {
    const items = name === 'People' ? from.people(searchTerm, 12, signal) : name === 'Artists' ? from.artists(undefined, false, { searchTerm, limit: 12 }).then((all) => all.Items)
      : from.items({ searchTerm, includeItemTypes, recursive: true, limit: 24, enableTotalRecordCount: false, ...(name === 'On TV' ? { limit: 300, sortBy: 'StartDate', fields: 'ChannelInfo,PrimaryImageAspectRatio' } : {}) }, signal).then((all) => (name === 'On TV' ? stillOn(all.Items).slice(0, 24) : all.Items))
    return { title: name, items: await items.catch((error) => { failures.push(error); return [] }) }
  }))
  if (failures.length === KINDS.length) throw failures[0]
  return found.filter((one) => one.items.length)
}

const WIDE = ['Episodes', 'Videos', 'On TV'], SQUARE = ['Albums', 'Artists', 'Songs', 'Playlists', 'Channels']

export function SearchPage({ focusOnOpen }: { focusOnOpen?: boolean }) {
  const page = useContext(KeyContext), [text, write] = useState(() => memoryOf(page).words ?? ''), [failure, setFailure] = useState<string | null>(null), now = revision.value, [results, setResults] = useState<Group[]>([]), [searched, setSearched] = useState(''), field = useRef<HTMLInputElement>(null)
  /** Return waits for results that belong to the words submitted. */
  const shown = useRef(''), awaited = useRef<string | null>(null)
  const { isCompact, poster: posterWidth, person, width } = metrics.value, isActive = useIsActive(), owner = client.value, term = text.trim()
  const [chosen, choose] = useState(memoryOf(page).tab), [focused, focus] = useState(false), [retry, again] = useState(0)
  const connected = !!seerrUser.value, scope = chosen ?? (connected ? 'Everything' : 'Library'), all = scope === 'Everything'
  const suggestions = useLoaded(all ? null : suggestionsRequest, { depends: String(tasteRevision.value) }).value, titles = useLoaded(titlesRequest).value
  usePageTitle('Explore')
  const select = (tab: string) => {
    if (scope === tab) return
    remember(page, { tab }); choose(tab); setResults([]); setFailure(null); setSearched(''); awaited.current = null; shown.current = ''
  }
  const setText = (words: string) => {
    if (!chosen && words.trim()) { choose(scope); remember(page, { tab: scope }) }
    remember(page, { words }); write(words)
  }
  useEffect(() => {
    if (!isActive) { awaited.current = null; field.current?.blur(); return }
    remembered.refresh(); connectSeerr()
  }, [isActive])
  useEffect(() => {
    if (focusOnOpen && isActive) field.current?.focus({ preventScroll: true })
  }, [])
  const asked = topRequests.value, wasAsked = useRef(asked)
  useEffect(() => { if (asked !== wasAsked.current && isActive) field.current?.focus({ preventScroll: true }); wasAsked.current = asked }, [asked])
  useEffect(() => {
    if (awaited.current !== term) awaited.current = null
    if (!term || !owner || all && !connected) { shown.current = ''; setSearched(''); setResults([]); return }
    if (!isActive) return
    const stop = new AbortController()
    const showFor = (groups: Group[], final = false) => {
      if (stop.signal.aborted || client.peek() !== owner) return
      setResults(groups)
      shown.current = term
      if (final) setSearched(term)
      if (awaited.current === term && (groups.length || final)) { awaited.current = null; openFirst(groups) }
    }
    const known = all ? everything(term, titles ?? [], []) : matches(term, titles ?? [])
    setFailure(null)
    if (known.length) showFor(known)
    const timer = setTimeout(async () => {
      try {
        if (all) {
          const [first, second] = await Promise.all([searchSeerr(term), searchSeerr(term, 2).catch(() => [])])
          showFor(everything(term, titles ?? [], [...first, ...second]), true)
        } else {
          showFor(bestFirst(await ask(owner, term, stop.signal), term), true)
        }
      } catch (error) {
        if (stop.signal.aborted) return
        showFor(known, true)
        setFailure((error as Error).message)
      }
    }, 180)
    return () => { stop.abort(); clearTimeout(timer) }
  }, [term, owner, all, connected, titles, retry, now, isActive])

  const note = (item: Item) => rememberResult(item, term)
  const openFirst = (groups: Group[]) => { const first = groups[0]?.items[0]; if (first) { note(first); open(first) } }
  const submit = () => {
    if (!canHover) { field.current?.blur(); if (term && shown.current === term && results.length) remembered.searched(term); return }
    if (shown.current === term) openFirst(results); else awaited.current = term
  }
  const recent = remembered.memory.value.recent.slice(0, isCompact ? 8 : 12)
  return (
    <PageScroll class="search-page">
      <div class="stack">
        <div>
        <form class="search-field inset-x" role="search" onSubmit={(event) => { event.preventDefault(); submit() }}>
          <input ref={field} onFocus={() => focus(true)} class="field" type="search" enterkeyhint="search" placeholder="Search" aria-label="Search" value={text} autocomplete="off" autocorrect="off" autocapitalize="off" spellcheck={false} style={{ fontSize: Math.min(64, Math.max(34, width * 0.036)) }} onInput={(event) => setText(event.currentTarget.value)} />
          {!canHover && text && <IconButton icon="close" label="Clear" size={22} box={44} onClick={() => { setText(''); field.current?.focus() }} />}
        </form>
        <div class="search-scope" role="group" aria-label="Search in">
          {['Everything', 'Library'].map((option) => <TextOption key={option} title={option} isOn={scope === option} size={metrics.value.heading} dim={0.5} onClick={() => select(option)} />)}
        </div>
        </div>
        {all && !connected ? <div class="inset-x"><EmptyMessage text={seerrIssue.value || 'Connecting to Seerr…'} button={requestsEnabled.value ? 'Try again' : 'Turn on requests'} onClick={() => toggleSeerr(true)} /></div> : !term ? (
          <>
            {(!all || focused) && recent.length > 0 && <RecentList entries={recent} onSearch={setText} />}
            {all ? <Explore key={owner?.base} /> : !!suggestions?.length && (
              <section class="inset-x suggested">
                <RowTitle text="Suggested" />
                <CardGrid count={suggestions.length} width={posterWidth} shape="poster" card={(i) => ({ item: suggestions[i], shape: 'poster', opened: () => note(suggestions[i]) })} />
              </section>
            )}
          </>
        ) : <>
          {shown.current === term && results.map((group) => {
          const shape = WIDE.includes(group.title) ? 'wide' : SQUARE.includes(group.title) ? 'square' : 'poster', size = group.title === 'People' ? person : cardWidth(shape)
          return <Row key={group.title} title={group.title} items={group.items} width={size} card={(item) => (isProgram(item) ? programCard(item, size) : { item, shape, width: size, plays: item.Type === 'Episode' || isChannel(item), isNamed: !all || group.title === 'People', isFromTop: group.title === 'People', context: () => (isAudio(item) ? [item] : []), opened: () => note(item) })} />
        })}
          {searched === term && (!results.length || failure) && <div class="inset-x">
            {failure ? <EmptyMessage text={failure} button="Try again" onClick={() => again(retry + 1)} />
              : all ? <EmptyMessage text={`Nothing found for “${term}”.`} />
              : <EmptyMessage text={`“${term}” isn’t in your library.`} button="Search everything" onClick={() => select('Everything')} />}
          </div>}
        </>}
      </div>
    </PageScroll>
  )
}

/** What was opened from here or searched for before, newest first. */
function RecentList({ entries, onSearch }: { entries: remembered.Recent[]; onSearch: (words: string) => void }) {
  const { nav, isCompact, gap } = metrics.value, ids = entries.flatMap((one) => one.item ?? []).sort()
  const { value } = useLoaded<Item[]>(ids.length ? { key: 'recent', fetch: async (from) => (await from.items({ ids: ids.join(), enableTotalRecordCount: false })).Items } : null, { depends: ids.join() })
  return (
    <section class="inset-x recent">
      <header><RowTitle text="Recent" /><TextOption title="Clear" size={nav} onClick={remembered.forgetAll} /></header>
      <div style={{ gridTemplateColumns: `repeat(auto-fill, minmax(min(100%, ${isCompact ? 260 : 330}px), 1fr))`, columnGap: gap * 1.6 }}>
        {entries.map((entry) => <RecentLine key={remembered.idOf(entry)} entry={entry} item={entry.item ? value?.find((one) => one.Id === entry.item) ?? { Id: entry.item, Name: entry.name, Type: entry.type } : undefined} onSearch={onSearch} />)}
      </div>
    </section>
  )
}
function RecentLine({ entry, item, onSearch }: { entry: remembered.Recent; item?: Item; onSearch: (words: string) => void }) {
  const owner = client.value, name = entry.words ?? (item ? title(item) : ''), remove = () => remembered.forget(remembered.idOf(entry)), extra: Action[] = [{ title: 'Remove from Recent', run: remove }], second = item && kindLine(item)
  const { swallow, ...holds } = useItemMenu((x, y) => (item ? openItemMenu(item, x, y, { extra, canSelect: false }) : openAt(x, y, [{ entries: extra }], name)))
  const shape = item && shapeOf(item), isRound = item?.Type === 'Person' || item?.Type === 'MusicArtist', isPoster = !!item && !isRound && shape !== 'square' && !isChannel(item)
  const press = () => {
    if (swallow()) return
    if (entry.words) { remembered.searched(entry.words); return onSearch(entry.words) }
    if (!item) return
    if (item.Type === 'Episode' || isChannel(item)) play(item); else if (isAudio(item)) playAll([item]); else open(item)
    // Its turn to be first comes once the page is out of sight.
    setTimeout(() => remembered.opened(item), 600)
  }
  return (
    <div class="recent-line" {...holds} {...(item ? reaching(item, item.Type === 'Episode' || isAudio(item)) : {})}>
      <button type="button" onClick={press}>
        <span class={`recent-art ${isRound ? 'round' : isPoster ? 'upright' : ''}`}>{item ? <Cover item={item} art={owner && (isPoster ? poster(item, owner, pixels(50)) : artOf(item, shape!, owner, pixels(50)))} fit={isChannel(item) ? 'contain' : 'cover'} position={isRound ? 'top' : undefined} /> : <Icon name="search" size={23} />}</span>
        <span class="words"><b>{name}</b>{second && <span>{second}</span>}</span>
      </button>
      <IconButton icon="close" label={`Remove ${name} from Recent`} size={17} box={36} onClick={remove} />
    </div>
  )
}
export function kindLine(item: Item): string {
  const kinds: Record<string, string> = { Movie: 'Movie', Series: 'Show', Episode: item.SeriesName ?? 'Episode', Person: 'Person', BoxSet: 'Collection', MusicAlbum: item.AlbumArtist ?? 'Album', MusicArtist: 'Artist', Audio: item.AlbumArtist ?? 'Song', Playlist: 'Playlist', Book: 'Book', AudioBook: 'Audiobook', TvChannel: 'Channel', LiveTvChannel: 'Channel', Video: 'Video', MusicVideo: 'Video' }
  return [kinds[item.Type ?? ''], item.Type === 'Episode' ? episodeCode(item) : item.Type === 'Movie' || item.Type === 'Series' ? item.ProductionYear : null].filter(Boolean).join(' · ')
}
