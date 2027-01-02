// The window: pages that lie over one another, the bar over them, and what lies over everything.
import { untracked, useComputed, useSignalEffect } from '@preact/signals'
import { useEffect, useMemo, useRef, useState } from 'preact/hooks'
import { HomePage } from './pages/home'
import { FavoritesPage } from './pages/favorites'
import { GenrePage, LibraryPage } from './pages/library'
import { CollectionPage } from './pages/collection'
import { PersonPage } from './pages/person'
import { SearchPage } from './pages/search'
import { PasscodePage, SignInPage } from './pages/signin'
import { TitlePage } from './pages/title'
import { playback } from './player/playback'
import { enlarged } from './state/enlarged'
import { SeasonPicker } from './pages/request'
import { QuickSearch } from './ui/quick-search'
import { CategoryPage } from './pages/explore'
import { accountKey, client, current, expired, locked } from './state/accounts'
import { book, isCovered, photo, trailer, visibleLibraries } from './state/app'
import { PageContext, returns, revision } from './state/pages'
import { page, pages, pageTitle, type Page } from './state/router'
import { title } from './api/item'
import { ahead, lookAgain } from './ui/ahead'
import { TabBar, TopBar, useFooter } from './ui/bar'
import { fetchLater, later } from './ui/later'
import { closeMenu, MenuLayer } from './ui/menu'
import { isCompact } from './ui/metrics'
import { NoticeLine } from './ui/notice'
import { usePresence } from './ui/pieces'
import { KeyContext } from './ui/scroll'

// The first of these is the likeliest to be needed.
const DownloadsPage = later(() => import('./pages/downloads').then((one) => one.DownloadsPage), true)
const SizeOptions = later(() => import('./pages/downloads').then((one) => one.SizeOptions))
const Enlarged = later(() => import('./viewers/enlarged').then((one) => one.Enlarged))
const TransfersPage = later(() => import('./pages/transfers').then((one) => one.TransfersPage), true)
const RequestPage = later<{ id: string }>(() => import('./pages/request').then((one) => one.RequestPage), true)
const TastePage = later(() => import('./pages/taste').then((one) => one.TastePage), true)
const PlayerView = later(() => import('./player/view').then((one) => one.PlayerView))
const SettingsPage = later<{ account?: boolean }>(() => import('./pages/settings').then((one) => one.SettingsPage), true)
const LiveTVPage = later<{ id: string }>(() => import('./pages/livetv').then((one) => one.LiveTVPage), true)
const AlbumPage = later<{ id: string }>(() => import('./pages/album').then((one) => one.AlbumPage), true)
const ArtistPage = later<{ id: string }>(() => import('./pages/artist').then((one) => one.ArtistPage), true)
const PlayingPage = later(() => import('./pages/playing').then((one) => one.PlayingPage), true)
const ElsewherePage = later(() => import('./pages/elsewhere').then((one) => one.ElsewherePage), true)
const PlayingBar = later(() => import('./ui/playing-bar').then((one) => one.PlayingBar))
const PhotoViewer = later(() => import('./viewers/photo').then((one) => one.PhotoViewer))
const BookViewer = later(() => import('./viewers/book').then((one) => one.BookViewer))
const WrappedPage = later(() => import('./pages/wrapped').then((one) => one.WrappedPage))
const TrailerViewer = later(() => import('./viewers/trailer').then((one) => one.TrailerViewer))

function Contents({ page: { route } }: { page: Page }) {
  switch (route.page) {
    case 'home': return <HomePage />
    case 'downloads': return <DownloadsPage />
    case 'transfers': return <TransfersPage />
    case 'category': return <CategoryPage category={route.category} />
    case 'taste': return <TastePage />
    case 'request': return <RequestPage id={route.id} />
    case 'search': return <SearchPage focusOnOpen={route.focus} />
    case 'favorites': return <FavoritesPage />
    // It fills the window, like the player.
    case 'wrapped': return null
    case 'settings': return <SettingsPage account={route.account} />
    case 'playing': return <PlayingPage />
    case 'elsewhere': return <ElsewherePage />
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
  // Whoever goes by the keyboard comes back to where they were, and not to the top of the page.
  const last = useRef<HTMLElement | null>(null)
  useSignalEffect(() => {
    if (!isActive.value) return
    const timer = setTimeout(() => { if (document.activeElement === document.body && last.current?.isConnected && !last.current.matches('input, textarea')) last.current.focus({ preventScroll: true }) })
    return () => clearTimeout(timer)
  })
  return (
    <main class={`page ${isFront.value ? 'front' : ''} ${motion}`} inert={!isActive.value} onFocusIn={(event) => { last.current = event.target as HTMLElement }}>
      <PageContext.Provider value={context}><KeyContext.Provider value={one.key}><Contents page={one} /></KeyContext.Provider></PageContext.Provider>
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
  // It's there from the first moment, also while the server is still asked what to play.
  const isOn = (playback.isActive.value && !playback.isAudio.value) || (playback.showsPlayer.value && playback.isPreparing.value), { isThere } = usePresence(isOn, 250)
  return isThere ? <div class={isOn ? '' : 'player leaving'}>{isOn && <PlayerView />}</div> : null
}

/** Has what might be opened next ready, unless a video needs the connection for itself. */
function useAhead() {
  useSignalEffect(() => { client.value; ahead.reset() })
  useSignalEffect(() => { ahead.rest(playback.isActive.value && !playback.isAudio.value || playback.showsPlayer.value) })
  useSignalEffect(() => { revision.value; untracked(() => ahead.again()) })
  useSignalEffect(() => { if (returns.value) untracked(lookAgain) })
  useSignalEffect(() => { if (visibleLibraries.value.length) untracked(() => ahead.places()) })
  useEffect(() => {
    let timer = 0
    const look = () => { clearTimeout(timer); if (document.hidden) timer = window.setTimeout(() => ahead.away(true), 15_000); else ahead.away(false) }
    document.addEventListener('visibilitychange', look)
    return () => { clearTimeout(timer); document.removeEventListener('visibilitychange', look) }
  }, [])
}

export function App() {
  useFooter()
  useSignalEffect(() => {
    const now = playback.item.value, name = playback.showsPlayer.value && now ? title(now) : current.value ? pageTitle.value : ''
    document.title = name ? `${name} · Bloom` : 'Bloom'
  })
  useSignalEffect(() => { if (isCovered.value || !client.value) closeMenu() })
  useAhead()
  useSignalEffect(() => { if (!client.value) return; const timer = setTimeout(fetchLater, 1500); return () => clearTimeout(timer) })
  if (!client.value) return <>{locked.value ? <PasscodePage key={accountKey(locked.value)} /> : <SignInPage key={accountKey(expired.value)} />}<NoticeLine /><MenuLayer /></>
  return (
    <div class="fill" key={accountKey(current.value)}>
      {/* A film that someone else starts can cover all this at any time, and it must not keep the keyboard then. */}
      <div class="bars" inert={isCovered.value}><TopBar /></div>
      <Pages />
      <div class="bars" inert={isCovered.value}>
        {isCompact.value && <TabBar />}
        <PlayingBar />
      </div>
      {enlarged.value && <Enlarged />}
      {photo.value && <PhotoViewer />}
      {book.value && <BookViewer key={book.value.Id} />}
      {trailer.value && <TrailerViewer />}
      {page.value.route.page === 'wrapped' && <WrappedPage />}
      <Player />
      <SizeOptions />
      <SeasonPicker />
      <QuickSearch />
      <NoticeLine />
      <MenuLayer />
    </div>
  )
}
