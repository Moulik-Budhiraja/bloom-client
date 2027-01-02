import { useEffect, useState } from 'preact/hooks'
import { length } from '../api/format'
import { artistLine, isAudio, rowId, runtime, title, yearLine } from '../api/item'
import type { Item } from '../api/types'
import { playback } from '../player/playback'
import { client } from '../state/accounts'
import { isFavorite, libraryChanged, open, playAll, setFavorite, show, type Action } from '../state/app'
import { useLoaded, usePageTitle } from '../state/pages'
import { albumRequest } from '../state/requests'
import { lookUp } from '../state/router'
import { ActionLine } from '../ui/action-line'
import { hashOf as blurOf, pixels, poster } from '../ui/art'
import { reachingPlay } from '../ui/card'
import { LongText } from '../ui/long-text'
import { Enlargeable } from '../ui/enlargeable'
import { metrics } from '../ui/metrics'
import { Cover } from '../ui/picture'
import { EmptyMessage, IconButton, PageTitle, SolidButton } from '../ui/pieces'
import { PageScroll, useScroller } from '../ui/scroll'
import { SongRow } from '../ui/songs'
import { SortableList } from '../ui/sortable'
import { togglePlay } from '../ui/playing-bar'
import { ArtistLink } from './artist'

const SKIPS = ['Play', 'Shuffle', 'Add to favorites', 'Remove from favorites']

/** An album or a playlist. */
export function AlbumPage({ id }: { id: string }) {
  const { value, failure, edit } = useLoaded(albumRequest(id)), item = value?.item ?? lookUp(id), songs = value?.items ?? [], all = metrics.value, owner = client.value, [showsMore, setShowsMore] = useState(false)
  usePageTitle(item?.Name)
  useEffect(() => { if (songs[0]) playback.getReady(songs[0], false, true) }, [songs[0]?.Id])
  if (!item) return failure ? <PageScroll><div class="inset-x"><EmptyMessage text={failure} button="Try again" onClick={libraryChanged} /></div></PageScroll> : null
  const art = all.isCompact ? Math.min(260, all.width * 0.6) : all.poster * 1.35, artist = item.AlbumArtists?.[0] ?? item.ArtistItems?.[0], seconds = songs.reduce((sum, song) => sum + runtime(song), 0)
  const facts = [yearLine(item), songs.length ? `${songs.length} ${songs.every(isAudio) ? 'song' : 'item'}${songs.length === 1 ? '' : 's'}` : null, seconds > 0 ? length(seconds) : null].filter(Boolean)
  const artwork = owner && poster(item, owner, pixels(art))
  return (
    <PageScroll>
      <div class="album inset-x" style={{ gap: all.isCompact ? 20 : all.gap * 2 }}>
        {(all.isCompact || all.width > 820) && <Enlargeable title={title(item)} hasPicture={!!artwork} style={{ width: art, height: art }}><Cover item={item} art={artwork} hash={blurOf(item, 'square')} isEager /></Enlargeable>}
        <div class="album-body">
          <PageTitle text={title(item)} />
          <div class="album-facts">
            {artist && <ArtistLink artist={artist} />}
            {facts.map((fact) => <span key={fact}>{fact}</span>)}
          </div>
          <div class="music-actions">
            <SolidButton title="Play" icon="play" isDisabled={!songs.length} {...reachingPlay(songs[0], true)} onClick={() => playAll(songs)} />
            {/* On a phone the options have the row to themselves. */}
            {!(all.isCompact && showsMore) && (
              <>
                <IconButton icon="shuffle" label="Shuffle" size={24} box={48} onClick={() => playAll(songs, 0, true)} />
                <IconButton icon={isFavorite(item) ? 'heartFilled' : 'heart'} label="Favorite" size={24} box={48} isOn={isFavorite(item)} onClick={() => setFavorite(!isFavorite(item), item)} />
              </>
            )}
            <ActionLine item={item} skips={SKIPS} onOpen={setShowsMore} />
          </div>
          {value && !songs.length ? <EmptyMessage text="There's nothing here yet." /> : !value && failure && <EmptyMessage text={failure} button="Try again" onClick={libraryChanged} />}
          {item.Type === 'Playlist' ? <Entries list={item} songs={songs} edit={(change) => edit((old) => ({ ...old, items: change(old.items) }))} /> : <Discs album={item} songs={songs} />}
          {item.Overview && <div class="album-about"><LongText text={item.Overview} lines={4} /></div>}
        </div>
      </div>
    </PageScroll>
  )
}

function Discs({ album, songs }: { album: Item; songs: Item[] }) {
  const discs = new Map<number, Item[]>()
  for (const song of songs) discs.set(song.ParentIndexNumber ?? 1, [...discs.get(song.ParentIndexNumber ?? 1) ?? [], song])
  return (
    <>
      {[...discs.keys()].sort((a, b) => a - b).map((disc) => (
        <section class="songs" key={disc}>
          {discs.size > 1 && <h2 class="disc">Disc {disc}</h2>}
          {discs.get(disc)!.map((song) => (
            <SongRow key={song.Id} item={song} number={song.IndexNumber ?? 0} showsArtist={artistLine(song) !== (album.AlbumArtist ?? '')} showsAlbum={false} onPlay={() => (playback.isActive.value && playback.entry.value?.item.Id === song.Id ? togglePlay() : playAll(songs, songs.indexOf(song)))} />
          ))}
        </section>
      ))}
    </>
  )
}

/** A playlist can be put in another order by dragging. */
function Entries({ list, songs, edit }: { list: Item; songs: Item[]; edit: (change: (songs: Item[]) => Item[]) => void }) {
  const scroller = useScroller()
  const remove = (song: Item) => {
    const entry = song.PlaylistItemId
    if (!entry) return
    edit((old) => old.filter((one) => one.PlaylistItemId !== entry))
    client.value?.removeFromPlaylist(list.Id, [entry]).catch(() => { show("The server didn't remove that."); libraryChanged() })
  }
  const move = (from: number, to: number) => {
    const entry = songs[from]?.PlaylistItemId
    if (!entry) return
    edit((old) => { const left = [...old], [song] = left.splice(from, 1); left.splice(to, 0, song); return left })
    client.value?.movePlaylistItem(list.Id, entry, to).catch(() => { show("The server didn't move that."); libraryChanged() })
  }
  const extra = (song: Item): Action[] => [...(isAudio(song) ? [] : [{ title: 'Details', run: () => { open(song) } }]), { title: 'Remove from this playlist', run: () => remove(song) }]
  if (!songs.length) return null
  return <SortableList label={title(list)} count={songs.length} height={58} edge={130} scroller={scroller} id={(i) => rowId(songs[i])} onMove={move} row={(i) => <SongRow item={songs[i]} showsArt showsAlbum={isAudio(songs[i])} extra={extra(songs[i])} onPlay={() => playAll(songs, i)} />} />
}
