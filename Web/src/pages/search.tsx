import { useContext, useEffect, useRef, useState } from 'preact/hooks'
import type { Client } from '../api/client'
import { episodeCode, isAudio, isChannel, isProgram, stillOn, title } from '../api/item'
import type { Item } from '../api/types'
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
export function matches(term: string, titles: Item[]): Group[] {
  const wanted = plain(term)
  const rank = (name?: string) => { const own = plain(name ?? ''), at = own.indexOf(wanted); return at < 0 ? null : at === 0 ? 0 : /[\p{L}\p{N}]/u.test(own[at - 1]) ? 2 : 1 }
  return ([['Movies', 'Movie'], ['Shows', 'Series'], ['Collections', 'BoxSet']] as const).flatMap(([name, type]) => {
    const found = titles.flatMap((item, index) => { const place = item.Type === type ? rank(item.Name) ?? rank(item.OriginalTitle) : null; return place == null ? [] : [{ place, index, item }] })
    return found.length ? [{ title: name, items: found.sort((a, b) => a.place - b.place || a.index - b.index).slice(0, 24).map((one) => one.item) }] : []
  })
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

export function SearchPage() {
  const page = useContext(KeyContext), [text, write] = useState(() => memoryOf(page).words ?? ''), [failure, setFailure] = useState<string | null>(null), now = revision.value, [results, setResults] = useState<Group[]>([]), [searched, setSearched] = useState(''), field = useRef<HTMLInputElement>(null)
  /** What's shown stays until there's something newer, so it can belong to fewer words than there are by now. Return waits for its own. */
  const shown = useRef(''), awaited = useRef<string | null>(null)
  const { isCompact, poster: posterWidth, person, width } = metrics.value, isActive = useIsActive(), owner = client.value, term = text.trim()
  const suggestions = useLoaded(suggestionsRequest, { age: 60, stays: true }).value, titles = useLoaded(titlesRequest).value
  usePageTitle('Search')
  const setText = (words: string) => { remember(page, { words }); write(words) }
  useEffect(() => { if (!isActive) { awaited.current = null; field.current?.blur(); return } remembered.refresh(); if (!canHover) return; const timer = setTimeout(() => field.current?.focus({ preventScroll: true }), 150); return () => clearTimeout(timer) }, [isActive])
  const asked = topRequests.value, wasAsked = useRef(asked)
  useEffect(() => { if (asked !== wasAsked.current && isActive) field.current?.focus({ preventScroll: true }); wasAsked.current = asked }, [asked])
  const showFor = (groups: Group[]) => {
    setResults(groups)
    shown.current = term
    if (awaited.current === term) { awaited.current = null; openFirst(groups) }
  }
  useEffect(() => {
    if (awaited.current !== term) awaited.current = null
    if (!term || !owner) { shown.current = ''; return setResults([]) }
    const known = matches(term, titles ?? [])
    if (known.length) showFor(known)
    const stop = new AbortController(), timer = setTimeout(async () => {
      try {
        const found = await ask(owner, term, stop.signal)
        if (stop.signal.aborted) return
        showFor(bestFirst(found, term))
        setFailure(null)
      } catch (error) {
        if (stop.signal.aborted) return
        // The titles that are here already still say something.
        showFor(known)
        setFailure((error as Error).message)
      }
      setSearched(term)
    }, 180)
    return () => { stop.abort(); clearTimeout(timer) }
    // It asks again by itself once the server is back.
  }, [term, owner, failure ? now : 0])

  // Keeps what was opened, which says more than the words that led to it.
  const note = (item: Item) => { if (!isProgram(item)) remembered.opened(item, term) }
  const openFirst = (groups: Group[]) => { const first = groups[0]?.items[0]; if (first) { note(first); open(first) } }
  const submit = () => {
    if (!canHover) { field.current?.blur(); if (term && results.length) remembered.searched(term); return }
    if (shown.current === term) openFirst(results); else awaited.current = term
  }
  const recent = remembered.memory.value.recent.slice(0, isCompact ? 8 : 12)
  return (
    <PageScroll class="search-page">
      <div class="stack">
        <form class="search-field inset-x" role="search" onSubmit={(event) => { event.preventDefault(); submit() }}>
          <input ref={field} class="field" type="search" enterkeyhint="search" placeholder="Search" aria-label="Search" value={text} autocomplete="off" autocorrect="off" autocapitalize="off" spellcheck={false} style={{ fontSize: Math.min(64, Math.max(34, width * 0.036)) }} onInput={(event) => setText(event.currentTarget.value)} />
          {!canHover && text && <IconButton icon="close" label="Clear" size={22} box={44} onClick={() => { setText(''); field.current?.focus() }} />}
        </form>
        {!term ? (
          <>
            {recent.length > 0 && <RecentList entries={recent} onSearch={setText} />}
            {!!suggestions?.length && (
              <section class="inset-x suggested">
                {recent.length > 0 && <RowTitle text="Suggested" />}
                <CardGrid count={suggestions.length} width={posterWidth} shape="poster" card={(i) => ({ item: suggestions[i], shape: 'poster', opened: () => note(suggestions[i]) })} />
              </section>
            )}
          </>
        ) : results.length ? results.map((group) => {
          const shape = WIDE.includes(group.title) ? 'wide' : SQUARE.includes(group.title) ? 'square' : 'poster', size = group.title === 'People' ? person : cardWidth(shape)
          return <Row key={group.title} title={group.title} items={group.items} width={size} card={(item) => (isProgram(item) ? programCard(item, size) : { item, shape, width: size, plays: item.Type === 'Episode' || isChannel(item), isNamed: true, isFromTop: group.title === 'People', context: () => (isAudio(item) ? [item] : []), opened: () => note(item) })} />
        }) : searched === term && <div class="inset-x"><EmptyMessage text={failure ?? `Nothing found for “${term}”.`} /></div>}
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
function kindLine(item: Item): string {
  const kinds: Record<string, string> = { Movie: 'Movie', Series: 'Show', Episode: item.SeriesName ?? 'Episode', Person: 'Person', BoxSet: 'Collection', MusicAlbum: item.AlbumArtist ?? 'Album', MusicArtist: 'Artist', Audio: item.AlbumArtist ?? 'Song', Playlist: 'Playlist', Book: 'Book', AudioBook: 'Audiobook', TvChannel: 'Channel', LiveTvChannel: 'Channel', Video: 'Video', MusicVideo: 'Video' }
  return [kinds[item.Type ?? ''], item.Type === 'Episode' ? episodeCode(item) : item.Type === 'Movie' || item.Type === 'Series' ? item.ProductionYear : null].filter(Boolean).join(' · ')
}
