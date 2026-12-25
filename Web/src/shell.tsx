// The window: pages that lie over one another, the bar over them, and what lies over everything.
import { useComputed, useSignalEffect } from '@preact/signals'
import { useMemo, useRef, useState } from 'preact/hooks'
import { HomePage } from './pages/home'
import { FavoritesPage } from './pages/favorites'
import { GenrePage, LibraryPage } from './pages/library'
import { CollectionPage } from './pages/collection'
import { PersonPage } from './pages/person'
import { SearchPage } from './pages/search'
import { PasscodePage, SignInPage } from './pages/signin'
import { TitlePage } from './pages/title'
import { playback } from './player/playback'
import { client, current, locked } from './state/accounts'
import { book, isCovered, photo, trailer } from './state/app'
import { PageContext } from './state/pages'
import { page, pages, pageTitle, type Page } from './state/router'
import { title } from './api/item'
import { TabBar, TopBar, useFooter } from './ui/bar'
import { later } from './ui/later'
import { closeMenu, MenuLayer } from './ui/menu'
import { isCompact } from './ui/metrics'
import { NoticeLine } from './ui/notice'
import { usePresence } from './ui/pieces'
import { PlaceContext } from './ui/scroll'

const SettingsPage = later(() => import('./pages/settings').then((one) => one.SettingsPage))
const LiveTVPage = later<{ id: string }>(() => import('./pages/livetv').then((one) => one.LiveTVPage))
const AlbumPage = later<{ id: string }>(() => import('./pages/album').then((one) => one.AlbumPage))
const ArtistPage = later<{ id: string }>(() => import('./pages/artist').then((one) => one.ArtistPage))
const PlayingPage = later(() => import('./pages/playing').then((one) => one.PlayingPage))
const PlayingBar = later(() => import('./ui/playing-bar').then((one) => one.PlayingBar))
const PhotoViewer = later(() => import('./viewers/photo').then((one) => one.PhotoViewer))
const BookViewer = later(() => import('./viewers/book').then((one) => one.BookViewer))
const TrailerViewer = later(() => import('./viewers/trailer').then((one) => one.TrailerViewer))
const PlayerView = later(() => import('./player/view').then((one) => one.PlayerView))

function Contents({ page: { route } }: { page: Page }) {
  switch (route.page) {
    case 'home': return <HomePage />
    case 'search': return <SearchPage />
    case 'favorites': return <FavoritesPage />
    case 'settings': return <SettingsPage />
    case 'playing': return <PlayingPage />
    case 'library': return <LibraryPage id={route.id} />
    case 'livetv': return <LiveTVPage id={route.id} />
    case 'title': return <TitlePage id={route.id} />
    case 'collection': return <CollectionPage id={route.id} />
    case 'album': return <AlbumPage id={route.id} />
    case 'artist': return <ArtistPage id={route.id} />
    case 'person': return <PersonPage id={route.id} />
    case 'genre': return <GenrePage id={route.id} library={route.library} />
  }
}

function PageLayer({ page: one, motion }: { page: Page; motion: 'arriving' | 'leaving' | '' }) {
  const isFront = useComputed(() => page.value.key === one.key), isActive = useComputed(() => isFront.value && !isCovered.value), context = useMemo(() => ({ isActive }), [])
  return (
    <main class={`page ${isFront.value ? 'front' : ''} ${motion}`} inert={!isActive.value}>
      <PageContext.Provider value={context}><PlaceContext.Provider value={`${one.at}/${one.key}`}><Contents page={one} /></PlaceContext.Provider></PageContext.Provider>
    </main>
  )
}

/** One page fades in over the last one, or out from over it on the way back. */
function Pages() {
  const all = pages.value, front = page.value, last = useRef(front), [, redraw] = useState(0), moving = useRef<{ leaving?: Page; arriving?: number; timer: number }>({ timer: 0 })
  if (last.current.key !== front.key) {
    const old = last.current, isGone = !all.some((one) => one.key === old.key)
    last.current = front
    clearTimeout(moving.current.timer)
    moving.current = { leaving: isGone && old.at >= front.at ? old : undefined, arriving: old.at < front.at ? front.key : undefined, timer: window.setTimeout(() => { moving.current = { timer: 0 }; redraw((n) => n + 1) }, 220) }
  }
  const { leaving, arriving } = moving.current
  return <>{[...all, ...(leaving ? [leaving] : [])].map((one) => <PageLayer key={one.key} page={one} motion={one === leaving ? 'leaving' : one.key === arriving ? 'arriving' : ''} />)}</>
}

/** Fades out when a video is closed. */
function Player() {
  const isOn = playback.isActive.value && !playback.isAudio.value, { isThere } = usePresence(isOn, 250)
  return isThere ? <div class={isOn ? '' : 'player leaving'}>{isOn && <PlayerView />}</div> : null
}

export function App() {
  useFooter()
  useSignalEffect(() => {
    const now = playback.item.value, name = playback.showsPlayer.value && now ? title(now) : current.value ? pageTitle.value : ''
    document.title = name ? `${name} · Bloom` : 'Bloom'
  })
  useSignalEffect(() => { if (isCovered.value) closeMenu() })
  if (!client.value) return <>{locked.value ? <PasscodePage key={locked.value.userId} /> : <SignInPage />}<NoticeLine /><MenuLayer /></>
  return (
    <div class="fill" key={current.value?.userId}>
      <Pages />
      {/* A film that someone else starts can cover all this at any time, and it must not keep the keyboard then. */}
      <div class="bars" inert={isCovered.value}>
        <TopBar />
        {isCompact.value && <TabBar />}
        <PlayingBar />
      </div>
      {photo.value && <PhotoViewer />}
      {book.value && <BookViewer key={book.value.Id} />}
      {trailer.value && <TrailerViewer />}
      <Player />
      <NoticeLine />
      <MenuLayer />
    </div>
  )
}
