import type { ComponentChildren } from 'preact'
import { useEffect, useRef, useState } from 'preact/hooks'
import { isChannel } from '../api/item'
import type { Item } from '../api/types'
import { client } from '../state/accounts'
import { lookUpMissing, type AnyArt } from './art'
import { blurUrl } from './blurhash'
import { Icon, type IconName } from './icons'

/** Pictures that were seen a moment ago are in the browser's memory, and appear with the page instead of fading in. */
const seen = new Set<string>()
const remember = (url: string) => { seen.add(url); if (seen.size > 3000) seen.delete(seen.values().next().value!) }

/** The address of a picture, looked up elsewhere when the server has none. */
export function useArt(art: AnyArt | null): { url: string | null; isLooking: boolean } {
  const key = !art ? '' : art.url ?? JSON.stringify(art.missing)
  const [found, setFound] = useState<{ key: string; url: string | null } | null>(null)
  useEffect(() => {
    if (!art || art.url !== undefined || !client.value) return
    let isOver = false
    lookUpMissing(art, client.value).then((url) => { if (!isOver) setFound({ key, url }) })
    return () => { isOver = true }
  }, [key])
  if (!art) return { url: null, isLooking: false }
  if (art.url !== undefined) return { url: art.url, isLooking: false }
  return found?.key === key ? { url: found.url, isLooking: false } : { url: null, isLooking: true }
}

interface PictureProps { url: string | null; /** A smaller version to look at until the whole one is in. */ first?: string | null; hash?: string; fit?: 'cover' | 'contain'; position?: string; isEager?: boolean; onFailure?: () => void; onReady?: (image: HTMLImageElement) => void }
/** A picture that's there at once when it was seen before, and fades in over its blurred preview when it wasn't. */
export function Picture({ url, first, hash, fit = 'cover', position, isEager = false, onFailure, onReady }: PictureProps) {
  const [ready, setReady] = useState<string | null>(null), [early, setEarly] = useState<string | null>(null)
  const wasSeen = !!url && seen.has(url), isReady = wasSeen || ready === url, blur = fit === 'cover' ? blurUrl(hash) : null
  const image = useRef<HTMLImageElement>(null)
  const done = (from: HTMLImageElement) => { if (!url || !from.naturalWidth) return; remember(url); setReady(url); onReady?.(from) }
  useEffect(() => { const element = image.current; if (element?.complete && element.naturalWidth) done(element) }, [url])
  const style = { objectFit: fit, objectPosition: position }
  return (
    <>
      {blur && <img class="layer blur" src={blur} alt="" aria-hidden />}
      {first && first !== url && !wasSeen && <img class={`layer fade ${early === first ? 'on' : ''}`} key={first} src={first} alt="" decoding="async" style={style} onLoad={() => setEarly(first)} />}
      {url && (
        <img
          key={url} ref={image} class={`layer ${wasSeen ? '' : `fade ${isReady ? 'on' : ''}`}`} src={url} alt="" decoding="async" loading={isEager ? 'eager' : 'lazy'} style={style} draggable={false}
          referrerpolicy="no-referrer" onLoad={(event) => done(event.currentTarget)} onError={() => onFailure?.()}
        />
      )}
    </>
  )
}

export function symbolOf(item: Item): IconName {
  switch (item.Type) {
    case 'Audio': case 'MusicAlbum': case 'MusicGenre': return 'note'
    case 'MusicArtist': case 'Person': return 'person'
    case 'Series': case 'Season': case 'Episode': case 'TvChannel': case 'LiveTvChannel': case 'Program': case 'LiveTvProgram': return 'tv'
    case 'Book': case 'AudioBook': return 'book'
    case 'Photo': case 'PhotoAlbum': return 'photo'
    case 'Playlist': return 'list'
    case 'Folder': case 'CollectionFolder': case 'UserView': return 'folder'
    default: return 'film'
  }
}

interface CoverProps { item: Item; art: AnyArt | null; hash?: string; fit?: 'cover' | 'contain'; position?: string; isEager?: boolean; children?: ComponentChildren }
/** An item's picture over a plain tile, or a symbol when it has none. */
export function Cover({ item, art, hash, fit, position, isEager }: CoverProps) {
  const { url, isLooking } = useArt(art), [failed, setFailed] = useState<string | null>(null)
  const has = isLooking || (!!url && failed !== url), channel = isChannel(item) ? item.ChannelNumber ?? item.Number : undefined
  return (
    <span class={`cover ${fit === 'contain' ? 'inset' : ''}`}>
      {!has && (channel ? <span class="number">{channel}</span> : <Icon name={symbolOf(item)} size={34} />)}
      {url && failed !== url && <Picture url={url} hash={hash} fit={fit} position={position} isEager={isEager} onFailure={() => setFailed(url)} />}
    </span>
  )
}
