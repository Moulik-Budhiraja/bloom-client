// The bar at the top, the places at the foot of a phone, and the menus under the icons.
import { useEffect, useLayoutEffect, useRef, useState } from 'preact/hooks'
import { bytes, left as timeLeft } from '../api/format'
import type { SyncGroup } from '../api/types'
import { playback } from '../player/playback'
import { sync } from '../player/syncplay'
import { activeDownload, canSave, downloadGroups, downloadProgress, downloads, streaming } from '../state/downloads'
import { accountKey, accountName, accounts, current, open as openAccount, openDashboard, signOut } from '../state/accounts'
import { addAccount, devices, go, hasBrightArt, isAdmin, isImmersive, place, placeOf, selection, selectionActions, show, showsBack, user, visibleLibraries } from '../state/app'
import { thisDevice } from '../state/device'
import { settings } from '../state/preferences'
import { nameOf } from '../state/remote'
import { back, hashOf, page, pages, route, same, type Route } from '../state/router'
import { Icon, type IconName } from './icons'
import { isWrappedSeason, watchWrappedSeason } from '../wrapped/season.js'
import { closeMenu, menu, openUnder, type Entry, type Part } from './menu'
import { isCompact } from './metrics'
import { Avatar, BackOption, FadingLine, IconButton, TextOption } from './pieces'
import { glass } from './scroll'

// MARK: What's in the menus

const inOrder = (entries: Entry[]) => entries.sort((a, b) => a.title.localeCompare(b.title, undefined, { numeric: true }))

export function accountParts(): Part[] {
  const now = current.value
  const entries: Entry[] = [{ title: 'Settings', run: () => go({ page: 'settings' }) }]
  if (isWrappedSeason()) entries.unshift({ title: 'Wrapped', run: () => { if (isWrappedSeason()) go({ page: 'wrapped' }) } })
  if (isAdmin.value) entries.push({ title: 'Admin dashboard', run: openDashboard })
  return [
    { entries },
    { entries: [...accounts.value.map((account): Entry => ({ id: accountKey(account), title: accountName(account), isOn: accountKey(account) === accountKey(now), run: () => { if (accountKey(account) !== accountKey(now)) openAccount(account) } })), { title: 'Add account', run: addAccount }] },
    { entries: [{ title: 'Sign out', run: () => { if (now) signOut(now) } }] },
  ]
}

export function deviceParts(isLooking = false): Part[] {
  const target = devices.target.value, others = [...devices.available.value]
  // The one that's playing stays in the list, even when the server has just lost sight of it.
  if (target && !others.some((one) => one.Id === target.Id)) others.push(target)
  const entries = others.map((one): Entry => {
    // Two apps on one phone go by the same name.
    const isAmbiguous = others.filter((other) => nameOf(other) === nameOf(one)).length > 1
    return { id: one.Id, title: [nameOf(one), isAmbiguous ? one.Client : null].filter(Boolean).join(', '), isOn: one.Id === target?.Id, run: () => devices.choose(one) }
  })
  return [
    { title: 'Play on', entries: [{ id: 'here', title: thisDevice, isOn: !target, run: () => devices.choose(null) }] },
    { entries: entries.length ? inOrder(entries) : [{ title: isLooking ? 'Looking for devices…' : 'Open Jellyfin on another device to control it here' }] },
  ]
}

export function togetherParts(isLooking = false): Part[] {
  if (sync.isActive.value) {
    const leave: Entry[] = [...(sync.canRejoin.value ? [{ title: 'Back to the video', run: () => { playback.unlock(); sync.rejoin() } }] : []), { title: 'Leave', run: sync.leave }]
    const people = sync.participants.value
    return people.length ? [{ title: sync.groupName.value ?? '', entries: people.map((name, i) => ({ id: `${name} ${i}`, title: name })) }, { entries: leave }] : [{ title: sync.groupName.value ?? '', entries: leave }]
  }
  const groups = sync.groups.value.map((group): Entry => ({ id: group.GroupId, title: group.GroupName ?? 'Group', run: () => join(group) }))
  const parts: Part[] = [{ entries: groups.length ? inOrder(groups) : [{ title: isLooking ? 'Looking for groups…' : 'No groups' }] }]
  if (user.value?.Policy?.SyncPlayAccess !== 'JoinGroups') parts.unshift({ entries: [{ title: 'Start a group', run: startGroup }] })
  parts[0].title = 'SyncPlay'
  return parts
}
async function startGroup() {
  // The group starts the film later on, when this touch is long forgotten.
  playback.unlock()
  const name = `${current.value?.userName ?? 'My'}’s group`
  try { await sync.create(name); show(`Started ${name}. Anything you play now, everyone sees.`) } catch { show("The server couldn't start a group.") }
}
async function join(group: SyncGroup) { playback.unlock(); try { await sync.join(group) } catch { show("That group couldn't be joined.") } }

// MARK: The icons

interface MenuButtonProps { icon: IconName; label: string; isOn?: boolean; size?: number; box?: number; parts: (isLooking: boolean) => Part[]; lookUp?: () => Promise<void> }
export function MenuButton({ icon, label, isOn, size = 23, box = 40, parts, lookUp }: MenuButtonProps) {
  const button = useRef<HTMLSpanElement>(null), isOpen = menu.value?.owner != null && menu.value.owner === button.current?.firstElementChild
  return (
    <span ref={button} class="menu-button">
      <IconButton icon={icon} label={label} size={size} box={box} isOn={isOn} expanded={isOpen} hasMenu onClick={(event) => openUnder(event.currentTarget, parts(!!lookUp), { label, isEnd: true, later: lookUp && (async () => { await lookUp(); return parts(false) }) })} />
    </span>
  )
}

export function BarIcons({ showsSearch = true }: { showsSearch?: boolean }) {
  const canSync = user.value?.Policy?.SyncPlayAccess !== 'None', isOpen = menu.value?.label === 'Account'
  // Close the old menu instead of moving a different action under the pointer.
  useLayoutEffect(() => {
    if (isOpen) return watchWrappedSeason(() => { if (menu.peek()?.label === 'Account') closeMenu(true) })
  }, [isOpen])
  return (
    <div class="icons">
      {canSync && <MenuButton icon="group" label="SyncPlay" isOn={sync.isActive.value} parts={togetherParts} lookUp={sync.isActive.value ? undefined : sync.lookUp} />}
      <MenuButton icon="cast" label="Play on" isOn={devices.target.value !== null} parts={deviceParts} lookUp={() => devices.refresh()} />
      {showsSearch && <IconButton icon="search" label="Search" isOn={route.value.page === 'search'} onClick={() => go({ page: 'search', focus: true })} />}
      {!isCompact.value && canSave() && <DownloadsButton />}
      <button type="button" class="avatar-button" title="Account" aria-label="Account" aria-haspopup="menu" aria-expanded={isOpen} onClick={(event) => openUnder(event.currentTarget, accountParts(), { label: 'Account', isEnd: true })}><Avatar name={current.value?.userName ?? ''} user={user.value} size={30} /></button>
    </div>
  )
}

export function downloadParts(): Part[] {
  const active = downloadGroups(downloads.peek()).slice(0, 10)
  const run = () => go({ page: 'downloads' })
  const moving = activeDownload.peek()
  const entries = active.map(({ entry, title, items }) => {
    const speed = moving?.file === entry.file ? moving.speed : 0
    const remaining = entry.total - entry.bytes
    const eta = !items.some((one) => one.size) && remaining > 0 && speed > 0 ? timeLeft(remaining / speed) : ''
    const state = entry.error ? 'Needs attention' : entry.paused ? 'Paused' : entry.retryAt ? 'Waiting for the server'
      : entry.size && streaming.peek() ? 'After playback' : moving?.file !== entry.file ? 'Queued'
        : [Math.min(99, Math.floor(100 * entry.progress)) + '%', speed > 0 && bytes(Math.round(speed)) + '/s', eta].filter(Boolean).join(' · ')
    return { id: entry.file, title: title + ' · ' + state, run }
  })
  return [{ entries: entries.length ? entries : [{ title: 'Nothing is downloading' }] }, { entries: [{ title: 'All downloads', run }] }]
}

function DownloadsButton() {
  const progress = downloadProgress.value, shown = menu.value?.label === 'Downloads'
  useEffect(() => {
    if (!shown) return
    const timer = setInterval(() => {
      const open = menu.peek()
      if (open?.label === 'Downloads') menu.value = { ...open, parts: downloadParts() }
    }, 1000)
    return () => clearInterval(timer)
  }, [shown])
  return <span class="downloads-button">
    <IconButton icon="download" label="Downloads" size={18} hasMenu expanded={menu.value?.label === 'Downloads'} isOn={route.value.page === 'downloads'} onClick={(event) => openUnder(event.currentTarget, downloadParts(), { label: 'Downloads', isEnd: true })} />
    <svg width="26" height="26" viewBox="0 0 28 28" aria-hidden="true">
      <circle cx="14" cy="14" r="12" fill="none" stroke="currentColor" opacity=".35" />
      {progress != null && <circle cx="14" cy="14" r="12" fill="none" stroke="currentColor" stroke-width="2" pathLength={1} stroke-dasharray={`${progress} 1`} transform="rotate(-90 14 14)" />}
    </svg>
  </span>
}

/** A place in the bar. It's a link, so that it can be opened in a tab of its own. */
function PlaceLink({ title, to, isOn }: { title: string; to: Route; isOn: boolean }) {
  return <a class={`option ${isOn ? 'on' : ''}`} href={hashOf(to)} data-text={title} aria-current={isOn ? 'page' : undefined} draggable={false} onClick={(event) => { if (event.metaKey || event.ctrlKey || event.shiftKey) return; event.preventDefault(); go(to) }}><span>{title}</span></a>
}
const currentPlace = () => placeOf(pages.value.filter((one) => one.at <= page.value.at).map((one) => one.route))

function Places({ hasHome }: { hasHome: boolean }) {
  const now = currentPlace(), isAt = (to: Route) => !!now && same(now, to)
  return (
    <FadingLine class="places" at={now ? hashOf(now) : null}>
      {hasHome && <PlaceLink title="Home" to={{ page: 'home' }} isOn={isAt({ page: 'home' })} />}
      {hasHome && <PlaceLink title="Explore" to={{ page: 'search' }} isOn={isAt({ page: 'search' })} />}
      {visibleLibraries.value.map((library) => <PlaceLink key={library.Id} title={library.Name ?? ''} to={place(library)} isOn={isAt(place(library))} />)}
      <PlaceLink title="Favorites" to={{ page: 'favorites' }} isOn={isAt({ page: 'favorites' })} />
    </FadingLine>
  )
}

/** What can be done to the chosen items, in place of the bar. */
function SelectionLine() {
  const [submenu, setSubmenu] = useState<string | null>(null), actions = selectionActions.value, inside = actions.find((one) => one.title === submenu), count = selection.value.length
  return (
    <>
      <span class="chosen-count" role="status">{count} selected</span>
      <FadingLine key={submenu ?? ''} class="appears">
        {inside ? <><BackOption title={inside.title} onClick={() => setSubmenu(null)} />{inside.children?.map((child) => <TextOption key={child.title} title={child.title} dim={0.88} onClick={() => child.run?.()} />)}</>
          : actions.map((action) => <TextOption key={action.title} title={action.title} dim={0.8} onClick={() => (action.children ? setSubmenu(action.title) : action.run?.())} />)}
      </FadingLine>
      <TextOption title="Done" isOn onClick={() => { selection.value = [] }} />
    </>
  )
}

export function TopBar() {
  const isSelecting = selection.value.length > 0, immersive = isImmersive.value && !isSelecting, compact = isCompact.value, now = route.value
  if ((now.page === 'playing' || now.page === 'elsewhere') && !isSelecting) return null
  // On a phone the libraries and favourites are one place, with the other ones beside it.
  const isPlace = !showsBack.value && now.page !== 'home' && now.page !== 'search'
  const title = now.page === 'home' ? 'Home' : now.page === 'settings' ? 'Settings' : null
  return (
    <header class={`top ${immersive && hasBrightArt.value ? 'bright' : ''}`}>
      <div class="glass" style={{ opacity: immersive ? 0 : isSelecting && isImmersive.value ? 1 : glass.value }} />
      <div class="bar">
        {showsBack.value && !(isSelecting && compact) && <IconButton icon="back" label="Back" size={26} box={compact ? 44 : 40} class="leave" onClick={() => { if (isSelecting) selection.value = []; else back() }} />}
        {isSelecting ? <SelectionLine /> : immersive ? null : compact
          ? <>{isPlace ? <Places hasHome={false} /> : title && <h1 class={`place-title ${showsBack.value ? 'deeper' : ''}`}>{title}</h1>}{now.page === 'home' && <BarIcons showsSearch={false} />}</>
          : <><Places hasHome /><BarIcons /></>}
      </div>
    </header>
  )
}

/** Where each of a phone's places was left. */
const left = new Map<string, { to: Route; key: number }>()
export function TabBar() {
  const now = currentPlace(), account = accountKey(current.value), last = settings.value.lastLibrary[account], all = visibleLibraries.value
  // Something to watch, before anyone has chosen.
  const library = all.find((one) => one.Id === last) ?? all.find((one) => ['movies', 'tvshows'].includes(one.CollectionType ?? '')) ?? all[0]
  const isSearch = pages.value.some((one) => one.at <= page.value.at && one.route.page === 'search') && now?.page === 'search'
  const lit = page.value.route.page === 'downloads' ? 'Downloads' : isSearch ? 'Explore' : !now ? '' : now.page === 'home' ? 'Home' : 'Library'
  // The place that's open goes to its first page, or to the top of it. The others are as they were left.
  const press = (title: string, to: Route) => {
    if (title === lit) return go(to)
    if (lit) left.set(`${account}/${lit}`, { to: page.value.route, key: page.value.key })
    const there = left.get(`${account}/${title}`)
    if (there) go(there.to, there.key); else go(to)
  }
  const tab = (title: string, icon: IconName, to: Route) => <a class={title === lit ? 'on' : ''} href={hashOf(to)} aria-current={title === lit ? 'page' : undefined} onClick={(event) => { event.preventDefault(); press(title, to) }}><Icon name={icon} size={25} />{title}</a>
  return (
    <footer class={`tabs ${isImmersive.value ? 'away' : ''}`}>
      <nav>
        {tab('Home', 'home', { page: 'home' })}
        {tab('Library', 'library', library ? place(library) : { page: 'favorites' })}
        {tab('Explore', 'search', { page: 'search' })}
        {canSave() && tab('Downloads', 'download', { page: 'downloads' })}
      </nav>
    </footer>
  )
}

const hasMusic = () => playback.isActive.value && playback.isAudio.value
/** Music that plays here comes first, unless another device was chosen. */
export const showsElsewhere = () => devices.target.value !== null || (devices.bar.value !== null && !hasMusic())
/** Room for what's playing, here or on another device, at the foot of the window. */
export const showsFooter = () => route.value.page !== 'elsewhere' && (showsElsewhere() || (hasMusic() && route.value.page !== 'playing'))
export function useFooter() {
  const compact = isCompact.value, bar = showsFooter() ? 84 : 0
  useEffect(() => {
    const style = document.documentElement.style, foot = compact ? 'var(--safe-bottom)' : '0px'
    style.setProperty('--page-footer', `calc(${bar}px + ${foot})`)
    style.setProperty('--footer', `calc(${bar + (compact ? 52 : 0)}px + ${foot})`)
  }, [bar, compact])
}
