import { useLayoutEffect, useRef, useState } from 'preact/hooks'
import { artistLine, isAudio, linkedArtists, runtime, title } from '../api/item'
import { clock } from '../api/format'
import type { Item } from '../api/types'
import { playback } from '../player/playback'
import { client } from '../state/accounts'
import { isFavorite, openId, selection, toggleSelection, type Action } from '../state/app'
import { canHover } from '../state/device'
import { hashOf } from '../state/router'
import { pixels, poster } from './art'
import { openItemMenu, reachingPlay, useItemMenu } from './card'
import { Icon } from './icons'
import { metrics } from './metrics'
import { Cover } from './picture'
import { useScroller } from './scroll'

function MusicLink({ id, name, page, text = name }: { id?: string; name?: string; page: 'album' | 'artist'; text?: string }) {
  if (!id) return <>{text}</>
  return <a class="word-link" href={hashOf({ page, id })} draggable={false} onClick={(event) => {
    if (event.metaKey || event.ctrlKey || event.shiftKey) return
    event.preventDefault()
    openId(id, page === 'album' ? 'MusicAlbum' : 'MusicArtist', name)
  }}>{text}</a>
}

export function Artists({ item }: { item: Item }) {
  const credits = linkedArtists(item)
  return <>{credits.length ? credits.map((one, index) => <MusicLink key={index} id={one.Id} name={one.Name} page="artist" text={one.Name + (index + 1 < credits.length ? ', ' : '')} />) : artistLine(item)}</>
}
export const SongAlbum = ({ item, text }: { item: Item; text?: string }) => <MusicLink id={item.AlbumId} name={item.Album} page="album" text={text} />

export interface SongRowProps {
  item?: Item
  number?: number
  showsArt?: boolean
  showsArtist?: boolean
  showsAlbum?: boolean
  extra?: Action[]
  onPlay: () => void
}
/** One song in a list, with the number of its track or the cover of its album. */
export function SongRow({ item, number, showsArt = false, showsArtist = true, showsAlbum = true, extra, onPlay }: SongRowProps) {
  const { isCompact, width } = metrics.value, owner = client.value, isCurrent = !!item && playback.item.value?.Id === item.Id && playback.isActive.value, isChosen = !!item && selection.value.some((one) => one.Id === item.Id)
  const { swallow, ...holds } = useItemMenu((x, y) => item && openItemMenu(item, x, y, { extra }), !!item), artist = item ? artistLine(item) : ''
  const links = item && canHover && !selection.value.length
  return (
    <div class={`song ${showsArt || isCompact ? 'tall' : ''} ${isCurrent ? 'now' : ''} ${isChosen ? 'chosen' : ''}`} {...holds} {...reachingPlay(item, true)}>
      <button type="button" class="play-song" disabled={!item} aria-current={isCurrent || undefined} aria-label={item && title(item)} onClick={() => { if (swallow() || !item) return; if (selection.value.length) return toggleSelection(item); onPlay() }} />
      {showsArt ? <span class="song-art">{item && <Cover item={item} art={owner && poster(item, owner, pixels(44))} />}</span>
        : number != null && <span class="song-number"><span class="numbers">{number}</span><Icon name="volume" size={18} /><Icon name={isCurrent && !playback.isPaused.value ? 'pause' : 'play'} size={18} /></span>}
      <span class="song-name"><b>{item ? title(item) : ' '}</b>{isCompact && showsArtist && artist && <span>{artist}</span>}</span>
      {showsArtist && !isCompact && <span class="song-more">{links && isAudio(item) ? <Artists item={item} /> : artist}</span>}
      {showsAlbum && width > 1000 && <span class="song-more">{links && item.Album ? <SongAlbum item={item} /> : item?.Album}</span>}
      {item && isFavorite(item) ? <Icon name="heartFilled" size={14} label="Favorite" /> : !isCompact && <span class="song-heart" />}
      <span class="song-time numbers">{item ? clock(runtime(item)) : ''}</span>
    </div>
  )
}

const HEIGHT = 58
/** A long list of songs. Only those that are near are made. */
export function SongList({ count, item, onRange, onPlay }: { count: number; item: (index: number) => Item | undefined; onRange?: (from: number, to: number) => void; onPlay: (index: number) => void }) {
  const box = useRef<HTMLDivElement>(null), scroller = useScroller(), [[from, to], setRange] = useState<[number, number]>([0, 30])
  useLayoutEffect(() => {
    const view = scroller.current!
    const look = () => {
      const top = view.getBoundingClientRect().top - box.current!.getBoundingClientRect().top, start = Math.max(0, Math.floor((top - view.clientHeight) / HEIGHT)), end = Math.min(count, Math.ceil((top + 2 * view.clientHeight) / HEIGHT))
      setRange((old) => (old[0] === start && old[1] === end ? old : [start, end]))
    }
    look()
    view.addEventListener('scroll', look, { passive: true })
    addEventListener('resize', look)
    return () => { view.removeEventListener('scroll', look); removeEventListener('resize', look) }
  }, [count])
  useLayoutEffect(() => { if (count) onRange?.(from, Math.min(count, to)) }, [from, to, count])
  const rows = []
  for (let i = from; i < Math.min(count, to); i++) rows.push(<SongRow key={i} item={item(i)} showsArt onPlay={() => onPlay(i)} />)
  return <div class="songs" ref={box} style={{ height: count * HEIGHT }}><div style={{ transform: `translateY(${from * HEIGHT}px)` }}>{rows}</div></div>
}
