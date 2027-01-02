import { useEffect, useRef, useState } from 'preact/hooks'
import { title, yearLine } from '../api/item'
import type { Item, NamedId } from '../api/types'
import { contents } from '../player/queue'
import { playback } from '../player/playback'
import { client } from '../state/accounts'
import { isFavorite, libraryChanged, openId, play, playAll, setFavorite } from '../state/app'
import { useLoaded, usePageTitle } from '../state/pages'
import { artistRequest } from '../state/requests'
import { hashOf, lookUp } from '../state/router'
import { ActionLine } from '../ui/action-line'
import { ahead } from '../ui/ahead'
import { pixels, poster } from '../ui/art'
import { LongText } from '../ui/long-text'
import { Enlargeable } from '../ui/enlargeable'
import { metrics } from '../ui/metrics'
import { Cover } from '../ui/picture'
import { EmptyMessage, IconButton, PageTitle, RowTitle, SolidButton } from '../ui/pieces'
import { Row } from '../ui/rows'
import { PageScroll } from '../ui/scroll'
import { SongRow } from '../ui/songs'

/** Leads to an artist from wherever they're named. */
export function ArtistLink({ artist, text = artist?.Name ?? '' }: { artist?: NamedId; text?: string }) {
  if (!artist?.Id) return <span class="word-link">{text}</span>
  return <a class="word-link" href={hashOf({ page: 'artist', id: artist.Id })} draggable={false} onClick={(event) => { if (event.metaKey || event.ctrlKey || event.shiftKey) return; event.preventDefault(); openId(artist.Id, 'MusicArtist', artist.Name) }}>{text}</a>
}

export function ArtistPage({ id }: { id: string }) {
  const { value, failure } = useLoaded(artistRequest(id)), item = value?.item ?? lookUp(id), all = metrics.value, owner = client.value, size = all.poster * 1.1, [showsMore, setShowsMore] = useState(false)
  const [tracks, setTracks] = useState<Item[] | null>(null), loadingTracks = useRef(false)
  usePageTitle(item?.Name)
  useEffect(() => { setTracks(null); loadingTracks.current = false }, [owner, id])
  const warmTracks = (pressed: boolean) => {
    if (tracks?.[0]) { if (pressed) ahead.pressPlay(tracks[0], true); else ahead.hoverPlay(tracks[0], true, true); return }
    if (loadingTracks.current || !owner || !item) return
    loadingTracks.current = true
    void contents(owner, item).then((list) => {
      loadingTracks.current = false
      if (!list.length) return
      setTracks(list)
      playback.getReady(list[0], pressed, true)
    }, () => { loadingTracks.current = false })
  }
  if (!item) return failure ? <PageScroll><div class="inset-x"><EmptyMessage text={failure} button="Try again" onClick={libraryChanged} /></div></PageScroll> : null
  return (
    <PageScroll>
      <div class="stack">
        <div class="artist-top inset-x" style={{ gap: all.gap * 1.6 }}>
          {owner && item.ImageTags?.Primary && <Enlargeable title={title(item)} class="picture round" style={{ width: size, height: size }}><Cover item={item} art={poster(item, owner, pixels(size))} isEager /></Enlargeable>}
          <div>
            <PageTitle text={title(item)} />
            <div class="music-actions">
              <SolidButton title="Play" icon="play" onPointerEnter={(event) => { if (event.pointerType === 'mouse') warmTracks(false) }} onPointerLeave={() => { if (tracks?.[0]) ahead.hoverPlay(tracks[0], false, true) }} onPointerDown={() => warmTracks(true)} onClick={() => (tracks?.length ? playAll(tracks) : play(item))} />
              {!(all.isCompact && showsMore) && (
                <>
                  <IconButton icon="shuffle" label="Shuffle" size={24} box={48} onClick={() => (tracks?.length ? playAll(tracks, 0, true) : play(item, { shuffled: true }))} />
                  <IconButton icon={isFavorite(item) ? 'heartFilled' : 'heart'} label="Favorite" size={24} box={48} isOn={isFavorite(item)} onClick={() => setFavorite(!isFavorite(item), item)} />
                </>
              )}
              <ActionLine item={item} skips={['Play', 'Shuffle', 'Add to favorites', 'Remove from favorites']} onOpen={setShowsMore} />
            </div>
          </div>
        </div>
        {!!value?.songs.length && (
          <section class="most-played inset-x">
            <RowTitle text="Most played" />
            <div class="songs">{value.songs.map((song, i) => <SongRow key={song.Id} item={song} showsArt showsArtist={false} onPlay={() => playAll(value.songs, i)} />)}</div>
          </section>
        )}
        {!!value?.albums.length && <Row title="Albums" items={value.albums} width={all.square} card={(one) => ({ item: one, width: all.square, subtitle: yearLine(one) ?? '' })} />}
        {!!value?.similar.length && <Row title="Similar artists" items={value.similar} width={all.square} card={(one) => ({ item: one, width: all.square })} />}
        {item.Overview && <div class="artist-about inset-x"><LongText text={item.Overview} lines={5} /></div>}
      </div>
    </PageScroll>
  )
}
