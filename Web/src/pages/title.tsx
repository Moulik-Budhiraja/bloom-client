import type { ComponentChildren } from 'preact'
import { useEffect, useLayoutEffect, useMemo, useRef, useState } from 'preact/hooks'
import { bitrate, bytes, left, length, longDate } from '../api/format'
import { audioOf, channelLabel, codecLabel, date, episodeCode, isBook, isMissing, rangeLabel, runtime, subtitlesOf, title, trackTitle, versionNames, videoOf, yearLine } from '../api/item'
import { TICKS, type Item, type MediaStream, type Person } from '../api/types'
import { playTheme, stopTheme } from '../player/theme'
import { playback } from '../player/playback'
import { client } from '../state/accounts'
import { canDownload, chosenSeason, dataOf, download, isFavorite, isPlayed, libraryChanged, openTrailer, play, setFavorite, setPlayed, user } from '../state/app'
import { returns, revision, useIsActive, useLoaded, usePageTitle } from '../state/pages'
import { settings } from '../state/preferences'
import { savedPlace } from '../state/reading'
import { openingSeason, titleRequest, type TitleData } from '../state/requests'
import { hashOf, lookUp, replace, routeOf } from '../state/router'
import { ActionLine } from '../ui/action-line'
import { ahead, placesOf } from '../ui/ahead'
import { hasNothing, hasOnlyCover, logo, poster, shapeOf } from '../ui/art'
import { Backdrop } from '../ui/backdrop'
import { reachingPlay, type CardProps } from '../ui/card'
import { frostAt } from '../ui/frost'
import { Icon } from '../ui/icons'
import { plain } from '../ui/long-text'
import { cardWidth, metrics } from '../ui/metrics'
import { useArt, useFailure } from '../ui/picture'
import { EmptyMessage, FadingLine, IconButton, SolidButton, TextOption } from '../ui/pieces'
import { Row } from '../ui/rows'
import { PageScroll } from '../ui/scroll'

export function TitlePage({ id }: { id: string }) {
  const [early, setEarly] = useState<Item | null>(null), known = useMemo(() => lookUp(id), [id])
  const { value, failure } = useLoaded(titleRequest(id, (item) => { if (item.Type !== 'Season' && routeOf(item)?.page === 'title') setEarly(item) }), { depends: String(user.value?.Configuration?.DisplayMissingEpisodes === true) })
  const first = known?.Name ? known : early?.Id === id ? early : undefined, item = value?.item ?? first
  usePageTitle(item && (item.Type === 'Episode' && item.SeriesName ? `${item.SeriesName}: ${title(item)}` : title(item)))
  // An address can be for something that has another kind of page.
  useEffect(() => {
    if (!value) return
    if (value.item.Type === 'Season' && value.item.SeriesId) { chosenSeason.value = id; return replace({ page: 'title', id: value.item.SeriesId }) }
    const to = routeOf(value.item)
    if (to && to.page !== 'title') replace(to)
  }, [value?.item.Id])
  if (!item) return failure ? <PageScroll><div class="inset-x"><EmptyMessage text={failure} button="Try again" onClick={libraryChanged} /></div></PageScroll> : null
  return <Title item={item} data={value} />
}

function Title({ item, data }: { item: Item; data?: TitleData }) {
  const owner = client.value, all = metrics.value, page = useRef<HTMLDivElement>(null), [isClear, setClear] = useState(true), isActive = useIsActive()
  const isEmpty = !!owner && hasNothing(item, owner), onlyCover = !!owner && hasOnlyCover(item, owner)
  const move = (top: number) => {
    const amount = frostAt(top, metrics.peek().height), style = page.current?.style
    style?.setProperty('--frost', String(amount))
    page.current?.classList.toggle('frosted', amount > 0)
    page.current?.classList.toggle('whole', amount >= 1)
    setClear(amount < 0.5)
  }
  useEffect(() => {
    if (!isActive || !owner || !settings.peek().showBackdropMusic || playback.isActive.peek()) return
    let isOver = false
    owner.themeMedia(item.Id).then((found) => { const song = found.ThemeSongsResult?.Items[0]; if (song && !isOver && !playback.isActive.peek()) playTheme(owner.streamUrl(song, true)) }, () => {})
    return () => { isOver = true; stopTheme() }
  }, [item.Id, isActive])
  return (
    <div class={`title-page on-art ${isEmpty ? 'plain' : ''}`} ref={page}>
      <Backdrop item={item} isCovered={onlyCover} isClear={isClear} />
      <PageScroll hasTop={false} onMove={move}>
        <Front item={item} data={data} onlyCover={onlyCover} isEmpty={isEmpty} />
        <div class="rest" style={{ gap: Math.min(76, Math.max(40, all.width * 0.04)) }}>
          <About item={item} />
          {((data?.seasons.length ?? 0) > 0 || item.Type === 'Episode') && data && <Episodes data={data} />}
          <Everyone people={item.People ?? []} />
          {data && data.extras.length > 0 && <Row title="Extras" items={data.extras} width={all.still} card={(extra) => ({ item: extra, shape: 'wide', width: all.still, subtitle: runtime(extra) > 0 ? length(runtime(extra)) : '', plays: true })} />}
          {data && data.collections.length > 0 && <Row title="Collections" items={data.collections} width={all.poster} card={(set) => ({ item: set, shape: 'poster', width: all.poster })} />}
          {data && data.similar.length > 0 && <Similar items={data.similar} />}
          <Details item={item} />
        </div>
      </PageScroll>
    </div>
  )
}
function Similar({ items }: { items: Item[] }) {
  const shape = shapeOf(items[0]), width = cardWidth(shape)
  return <Row title="More like this" items={items} width={width} card={(item) => ({ item, shape, width })} />
}
function About({ item }: { item: Item }) {
  const tagline = item.Taglines?.[0]
  if (!tagline && !item.Overview) return <div class="about" />
  return <div class="about">{tagline && <p class="tagline">{tagline}</p>}{item.Overview && <p class="selectable">{plain(item.Overview)}</p>}</div>
}

// MARK: The first screen

function Front({ item, data, onlyCover, isEmpty }: { item: Item; data?: TitleData; onlyCover: boolean; isEmpty: boolean }) {
  const { width, height, isTall, isCompact } = metrics.value, owner = client.value, [showsMore, setShowsMore] = useState(false)
  const cover = useArt(onlyCover && owner ? poster(item, owner, 900) : null).url, [hasFailed, fail] = useFailure(cover)
  const isShow = item.Type === 'Series', target = isShow ? data?.upNext ?? item : item, trailers = item.RemoteTrailers ?? []
  const words = isShow && !data ? 'Play' : playTitle(item, target), isActive = useIsActive(), isKnown = isShow ? !!data?.upNext : !isMissing(item) && !isBook(item)
  useEffect(() => { if (isActive && isKnown) return ahead.open(target) }, [isActive, isKnown, placesOf([target])])
  const main = !isMissing(item) && <SolidButton title={words} icon={isBook(item) ? 'book' : 'play'} isWide={isCompact} {...(!isBook(item) ? reachingPlay(target) : {})} onClick={() => play(target)} />
  const played = isPlayed(item), marked = isBook(item) ? (played ? 'Read' : 'Mark as read') : played ? 'Watched' : 'Mark as watched'
  const buttons = (
    <>
      {(data?.trailer || trailers.length > 0) && <IconButton icon="clapper" label="Trailer" size={22} box={48} {...reachingPlay(data?.trailer ?? undefined)} onClick={() => { if (data?.trailer) play(data.trailer); else openTrailer(trailers.at(-1)!.Url!) }} />}
      <IconButton icon="check" label={marked} size={24} box={48} isOn={played} class="mark" onClick={() => setPlayed(!played, item)} />
      <IconButton icon={isFavorite(item) ? 'heartFilled' : 'heart'} label="Favorite" size={24} box={48} isOn={isFavorite(item)} onClick={() => setFavorite(!isFavorite(item), item)} />
      {isCompact && canDownload.value && !isMissing(item) && <IconButton icon="download" label="Download" size={24} box={48} onClick={() => download([item])} />}
    </>
  )
  return (
    <section class="first" style={isEmpty ? undefined : { height }}>
      {cover && !hasFailed && <img class="only-cover appears" src={cover} alt="" style={{ maxWidth: width * (isTall ? 0.6 : 0.4), maxHeight: height * 0.42 }} onError={fail} />}
      <TitleArt item={item} />
      <ul class="facts">{facts(item, data).map((one) => <li key={one}>{one}</li>)}</ul>
      {isCompact
        ? <div class="actions">{main}<div class="spread">{!showsMore && buttons}<ActionLine item={item} skips={['Download']} onPage onOpen={setShowsMore} /></div></div>
        : <div class="actions">{main}{buttons}<ActionLine item={item} onPage /></div>}
    </section>
  )
}

function facts(item: Item, data?: TitleData): string[] {
  const list: (string | null | undefined | false)[] = []
  if (item.Type === 'Episode') { const when = date(item.PremiereDate); list.push(episodeCode(item), when && longDate(when)) } else list.push(yearLine(item))
  const isShow = item.Type === 'Series'
  if (isShow && data && data.seasons.length > 1) list.push(`${data.seasons.length} seasons`)
  if (!isShow && !isBook(item) && runtime(item) > 0) list.push(length(runtime(item)))
  list.push(item.OfficialRating)
  return list.filter((one): one is string => !!one)
}

function playTitle(item: Item, target: Item): string {
  if (isBook(item)) return savedPlace(item) > 0 ? 'Continue reading' : 'Read'
  const ticks = dataOf(target)?.PlaybackPositionTicks ?? 0
  if (item.Type === 'Series') { const code = episodeCode(target); return code ? `${ticks > 0 ? 'Resume' : 'Play'} ${code}` : 'Play' }
  return ticks > 0 && runtime(target) > 0 ? `Resume, ${left(runtime(target) - ticks / TICKS)}` : 'Play'
}

/** Logos that couldn't be loaded, each with the connection it was tried on. */
const failed = new Set<string>()
/** The title as its logo when the server has one, and as large type when it doesn't. */
function TitleArt({ item }: { item: Item }) {
  const { width, height, isCompact, isTall } = metrics.value, owner = client.value, { url, isLooking } = useArt(owner && settings.value.showsLogos ? logo(item, owner) : null), [, redraw] = useState(0)
  const isEpisode = item.Type === 'Episode', attempt = `${returns.value} ${url}`, hasLogo = !!url && !failed.has(attempt), name = title(item)
  const size = isEpisode ? Math.min(56, Math.max(isCompact ? 30 : 34, width * 0.032)) : Math.min(132, Math.max(isCompact ? 46 : 54, width * 0.07)) * (name.length > 26 ? 0.68 : 1)
  return (
    <div class="title-art">
      {hasLogo ? <img class="logo" key={url} src={url} alt={item.SeriesName ?? name} style={{ maxWidth: Math.min(width * (isCompact ? 0.72 : 0.4), 760), maxHeight: Math.min(height * (isTall ? 0.16 : 0.27), 300) }} onLoad={(event) => event.currentTarget.classList.add('on')} ref={(image) => { if (image?.complete && image.naturalWidth) image.classList.add('on') }} onError={() => { failed.add(attempt); redraw((n) => n + 1) }} />
        : isEpisode && item.SeriesName && !isLooking && <div class="series">{item.SeriesName}</div>}
      {(isEpisode || !hasLogo && !isLooking) ? <h1 style={{ fontSize: size, maxWidth: isCompact ? undefined : width * 0.72 }}>{name}</h1> : <h1 class="unseen">{name}</h1>}
    </div>
  )
}

// MARK: Further down

function Episodes({ data }: { data: TitleData }) {
  const { item, seasons } = data, { still, heading } = metrics.value, owner = client.value, isShow = item.Type === 'Series', series = isShow ? item.Id : item.SeriesId
  const [chosen, setChosen] = useState<string | null>(null), [lists, setLists] = useState<Record<string, Item[]>>(data.episodes ?? {}), missing = user.value?.Configuration?.DisplayMissingEpisodes === true, [failure, setFailure] = useState<string | null>(null), changes = revision.value
  const wanted = chosenSeason.value
  useLayoutEffect(() => { if (wanted && seasons.some((one) => one.Id === wanted)) { setChosen(wanted); chosenSeason.value = null } }, [wanted])
  const opening = openingSeason(data), season = seasons.find((one) => one.Id === chosen) ?? opening, list = season ? lists[season.Id] : undefined
  useEffect(() => { if (data.episodes) setLists((old) => ({ ...old, ...data.episodes })) }, [data.episodes])
  useEffect(() => {
    if (!season || !series || !owner || data.episodes?.[season.Id]) return
    let isOver = false
    setFailure(null)
    owner.episodes(series, season.Id, missing).then((found) => { if (!isOver) setLists((old) => ({ ...old, [season.Id]: found })) }, (error) => { if (!isOver) setFailure(error.message) })
    return () => { isOver = true }
  }, [season?.Id, data, missing, changes])
  const now = isShow ? data.upNext?.Id : item.Id, start = Math.max(0, list?.findIndex((one) => one.Id === now) ?? 0)
  return (
    <div class="episodes" style={{ minHeight: still * 9 / 16 + 150 }}>
      <Row
        key={season?.Id} items={list ?? []} width={still} start={start} card={(one) => episodeCard(one, still, one.Id === item.Id)}
        title={<FadingLine at={season?.Id} role="tablist" label="Seasons">{seasons.map((one) => <TextOption key={one.Id} title={title(one)} isOn={one.Id === season?.Id} size={heading} dim={0.5} role="tab" onClick={() => setChosen(one.Id)} />)}</FadingLine>}
      />
      {!list && failure && <div class="inset-x"><EmptyMessage text={failure} button="Try again" onClick={libraryChanged} /></div>}
    </div>
  )
}
const episodeCard = (episode: Item, width: number, isCurrent: boolean): CardProps => ({
  item: episode, shape: 'wide', width, title: `${episode.IndexNumber != null ? `${episode.IndexNumber}. ` : ''}${title(episode)}`, overview: isMissing(episode) ? 'Not on the server' : plain(episode.Overview ?? ''), plays: !isMissing(episode), isCurrent, isDim: isMissing(episode),
})

export interface Credit extends Item { person: Person; roles: string[] }
/** Lists each person once, with everything they did. Directors come last, after the cast and the rest of the crew. */
export function oneTileEach(people: Person[]): Credit[] {
  const credits = new Map<string, Credit>()
  for (const person of [...people.filter((one) => one.Type !== 'Director'), ...people.filter((one) => one.Type === 'Director')]) {
    if (!person.Name) continue
    const key = person.Id ?? person.Name, role = person.Role || (person.Type === 'Actor' ? '' : person.Type === 'GuestStar' ? 'Guest' : person.Type ?? ''), known = credits.get(key)
    if (!known) credits.set(key, { Id: key, Name: person.Name, Type: 'Person', ImageTags: person.Id && person.PrimaryImageTag ? { Primary: person.PrimaryImageTag } : undefined, person, roles: role ? [role] : [] })
    else if (role && !known.roles.includes(role)) known.roles.push(role)
  }
  return [...credits.values()]
}
function Everyone({ people }: { people: Person[] }) {
  const { person: width } = metrics.value, all = oneTileEach(people)
  return all.length ? <Row title="Cast and crew" items={all} width={width} card={(one) => ({ item: one, shape: 'poster', width, subtitle: one.roles.join(', '), action: one.person.Id ? undefined : () => {}, isFromTop: true, isNamed: true, hasMenu: false })} /> : null
}

/** Everything about the file and the title that most people never need. */
function Details({ item }: { item: Item }) {
  const [isOpen, setOpen] = useState(false)
  return (
    <section class="details">
      <button type="button" class="fold" aria-expanded={isOpen} onClick={() => setOpen(!isOpen)}><h2 class="row-title">Details</h2><Icon name="forward" size={17} /></button>
      {isOpen && <DetailLines item={item} />}
    </section>
  )
}
function DetailLines({ item }: { item: Item }) {
  const line = (name: string, content: ComponentChildren) => (content ? <><dt>{name}</dt><dd class="selectable">{content}</dd></> : null)
  const when = date(item.PremiereDate), added = date(item.DateCreated), sources = item.MediaSources ?? [], names = versionNames(sources)
  const links = (all: { name: string; href: string; isAway?: boolean }[]) => all.map((one, i) => <><a href={one.href} target={one.isAway ? '_blank' : undefined} rel="noreferrer">{one.name}</a>{i < all.length - 1 && ', '}</>)
  return (
    <dl class="appears">
      {line('Genres', !!item.GenreItems?.length && links(item.GenreItems.filter((one) => one.Id).map((one) => ({ name: one.Name ?? '', href: hashOf({ page: 'genre', id: one.Id! }) }))))}
      {line('Studios', item.Studios?.map((one) => one.Name).filter(Boolean).join(', '))}
      {item.OriginalTitle !== item.Name && line('Original title', item.OriginalTitle)}
      {line('Rating', item.CommunityRating != null && item.CommunityRating.toFixed(1))}
      {line('Critics', item.CriticRating != null && `${Math.round(item.CriticRating)}%`)}
      {line(item.Type === 'Series' ? 'First aired' : 'Released', when && longDate(when))}
      {sources.map((source, i) => {
        const video = videoOf(source)
        return (
          <>
            {sources.length > 1 && <dt class="version">{names[i]}</dt>}
            {line('Video', video && describe(video))}
            {line('Audio', audioOf(source).map(describe).join('\n'))}
            {line('Subtitles', subtitlesOf(source).map((one) => [trackTitle(one), codecLabel(one)].filter(Boolean).join(', ')).join('\n'))}
            {line('File', [source.Container?.toUpperCase(), source.Size && bytes(source.Size), source.Bitrate && bitrate(source.Bitrate)].filter(Boolean).join(', '))}
            {line('Location', source.Path)}
          </>
        )
      })}
      {line('Added', added && longDate(added, false))}
      {line('Tags', item.Tags?.join(', '))}
      {line('Links', !!item.ExternalUrls?.length && links(item.ExternalUrls.filter((one) => /^https?:/.test(one.Url ?? '')).map((one) => ({ name: one.Name ?? '', href: one.Url!, isAway: true }))))}
    </dl>
  )
}
function describe(stream: MediaStream): string {
  if (stream.Type !== 'Video') return [trackTitle(stream), codecLabel(stream), channelLabel(stream.Channels)].filter(Boolean).join(', ')
  const rate = stream.RealFrameRate ?? stream.AverageFrameRate
  return [stream.Width && stream.Height && `${stream.Width} × ${stream.Height}`, codecLabel(stream), rangeLabel(stream) ?? 'SDR', rate && `${Number(rate.toFixed(2))} fps`, stream.BitRate && bitrate(stream.BitRate)].filter(Boolean).join(', ')
}
