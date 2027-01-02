import type { ComponentChildren } from 'preact'
import { signal } from '@preact/signals'
import { useEffect, useMemo, useRef, useState } from 'preact/hooks'
import { isChannel } from '../api/item'
import type { Item } from '../api/types'
import { client } from '../state/accounts'
import { returns } from '../state/pages'
import { clearLookups, lookUpMissing, type AnyArt } from './art'
import { blurUrl, clearBlurs } from './blurhash'
import { clearFrost } from './frost'
import { Icon, type IconName } from './icons'

/** Pictures that were seen a moment ago are in the browser's memory, and appear with the page instead of fading in. */
const revision = signal(0)
/** Bloom owns its lookup results and decoded previews. The browser manages its HTTP cache separately. */
export function clearArtwork(owner: string) {
  clearLookups(owner)
  clearFrost()
  clearBlurs()
  seen.clear()
  drawn.length = 0
  revision.value++
}
const seen = new Set<string>()
const remember = (url: string) => { seen.add(url); if (seen.size > 3000) seen.delete(seen.values().next().value!) }
export const wasSeen = (url: string) => seen.has(url)
/** Those that were drawn ahead of time, which a browser forgets as soon as nothing holds on to them. */
const drawn: HTMLImageElement[] = []
/** Has a picture here before it's shown. With `draws` it's also unpacked, so that it's there in the first frame. */
export async function fetchPicture(url: string, draws: boolean, isNext = false) {
  if (wasSeen(url)) return
  const image = new Image(), started = revision.peek()
  image.fetchPriority = isNext ? 'high' : 'low'
  image.decoding = 'async'
  const isIn = new Promise<boolean>((resolve) => { image.onload = () => resolve(true); image.onerror = () => resolve(false) })
  image.src = url
  if (!await isIn) return
  if (draws) await image.decode().catch(() => {})
  if (started !== revision.peek()) return
  if (draws) { drawn.push(image); if (drawn.length > 24) drawn.shift() }
  remember(url)
}

/** The address of a picture, looked up elsewhere when the server has none. */
export function useArt(art: AnyArt | null): { url: string | null; isLooking: boolean } {
  const key = !art ? '' : art.url ?? revision.value + JSON.stringify(art.missing)
  const [found, setFound] = useState<{ key: string; url: string | null } | null>(null)
  useEffect(() => {
    if (!art || art.url !== undefined || !client.value) return
    let isOver = false
    lookUpMissing(art, client.value).then((url) => { if (!isOver) setFound({ key, url }) })
    return () => { isOver = true }
  }, [key, returns.value])
  if (!art) return { url: null, isLooking: false }
  if (art.url !== undefined) return { url: art.url, isLooking: false }
  return found?.key === key ? { url: found.url, isLooking: false } : { url: null, isLooking: true }
}

/** Whether a picture couldn't be loaded, and a way to say so. It holds until the connection was gone and is back. */
export function useFailure(url: string | null): [boolean, () => void] {
  const [failed, setFailed] = useState(''), key = `${revision.value} ${returns.value} ${url}`
  return [failed === key, () => setFailed(key)]
}

interface PictureProps { url: string | null; /** It's on a card, one of many. */ isSmall?: boolean; /** A smaller version to look at until the whole one is in. */ first?: string | null; hash?: string; fit?: 'cover' | 'contain'; position?: string; isEager?: boolean; onFailure?: () => void; onReady?: (image: HTMLImageElement) => void }
/** A picture that's there at once when it was seen before, and fades in over its blurred preview when it wasn't. */
export function Picture({ url, isSmall = false, first, hash, fit = 'cover', position, isEager = false, onFailure, onReady }: PictureProps) {
  const [ready, setReady] = useState<string | null>(null), [early, setEarly] = useState<string | null>(null)
  const wasSeen = !!url && seen.has(url), isReady = wasSeen || ready === url
  // Drawing one takes about a millisecond, and nobody sees it behind a cover that's already here.
  const blur = useMemo(() => (fit === 'cover' && !(isSmall && wasSeen) ? blurUrl(hash, isSmall ? 32 : 64) : null), [url, hash, fit, isSmall])
  const image = useRef<HTMLImageElement>(null), [hasFailed, fail] = useFailure(url)
  const done = (from: HTMLImageElement) => { if (!url || !from.naturalWidth) return; remember(url); setReady(url); onReady?.(from) }
  useEffect(() => { const element = image.current; if (element?.complete && element.naturalWidth) done(element) }, [url])
  const style = { objectFit: fit, objectPosition: position }
  return (
    <>
      {blur && <img class="layer blur" src={blur} alt="" aria-hidden />}
      {first && first !== url && !wasSeen && <img class={`layer ${seen.has(first) ? '' : `fade ${early === first ? 'on' : ''}`}`} key={first} src={first} alt="" decoding="async" style={style} onLoad={() => { remember(first); setEarly(first) }} />}
      {url && !hasFailed && (
        <img
          key={url} ref={image} class={`layer ${wasSeen ? '' : `fade ${isReady ? 'on' : ''}`}`} src={url} alt="" decoding="async" loading={isEager ? 'eager' : 'lazy'} style={style} draggable={false}
          referrerpolicy="no-referrer" onLoad={(event) => done(event.currentTarget)} onError={() => { fail(); onFailure?.() }}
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
  const { url, isLooking } = useArt(art), [hasFailed, fail] = useFailure(url)
  const has = isLooking || (!!url && !hasFailed), channel = isChannel(item) ? item.ChannelNumber ?? item.Number : undefined
  return (
    <span class={`cover ${fit === 'contain' ? 'inset' : ''}`}>
      {!has && (channel ? <span class="number">{channel}</span> : <Icon name={symbolOf(item)} size={34} />)}
      {url && !hasFailed && <Picture url={url} isSmall hash={hash} fit={fit} position={position} isEager={isEager} onFailure={fail} />}
    </span>
  )
}
