import { useLayoutEffect, useRef, useState } from 'preact/hooks'
import { artistLine, runtime, title } from '../api/item'
import { clock } from '../api/format'
import type { Item } from '../api/types'
import { playback } from '../player/playback'
import { client } from '../state/accounts'
import { isFavorite, selection, toggleSelection, type Action } from '../state/app'
import { pixels, poster } from './art'
import { openItemMenu, reachingPlay, useItemMenu } from './card'
import { Icon } from './icons'
import { metrics } from './metrics'
import { Cover } from './picture'
import { useScroller } from './scroll'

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
  return (
    <button type="button" class={`song ${showsArt || isCompact ? 'tall' : ''} ${isCurrent ? 'now' : ''} ${isChosen ? 'chosen' : ''}`} disabled={!item} aria-current={isCurrent || undefined} {...holds} {...reachingPlay(item, true)} onClick={() => { if (swallow() || !item) return; if (selection.value.length) return toggleSelection(item); onPlay() }}>
      {showsArt ? <span class="song-art">{item && <Cover item={item} art={owner && poster(item, owner, pixels(44))} />}</span>
        : number != null && <span class="song-number"><span class="numbers">{number}</span><Icon name="volume" size={18} /><Icon name={isCurrent && !playback.isPaused.value ? 'pause' : 'play'} size={18} /></span>}
      <span class="song-name"><b>{item ? title(item) : ' '}</b>{isCompact && showsArtist && artist && <span>{artist}</span>}</span>
      {showsArtist && !isCompact && <span class="song-more">{artist}</span>}
      {showsAlbum && width > 1000 && <span class="song-more">{item?.Album ?? ''}</span>}
      {item && isFavorite(item) ? <Icon name="heartFilled" size={14} label="Favorite" /> : !isCompact && <span class="song-heart" />}
      <span class="song-time numbers">{item ? clock(runtime(item)) : ''}</span>
    </button>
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
