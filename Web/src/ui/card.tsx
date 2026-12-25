import type { JSX } from 'preact'
import { useRef } from 'preact/hooks'
import { isAudio, isChannel, isPhoto, subtitle as subtitleOf, title as titleOf } from '../api/item'
import type { Item } from '../api/types'
import { client } from '../state/accounts'
import { actionsFor, isPlayed, open, play, playAll, playFrom, progressOf, selection, selectionActions, showPhoto, toggleSelection, type Action } from '../state/app'
import type { PagedItems } from '../state/paged'
import { prefetch } from '../state/requests'
import { settings } from '../state/preferences'
import { hashOf as addressOf, routeOf } from '../state/router'
import { artOf, hashOf, pixels, RATIOS, shapeOf, type Shape } from './art'
import { Icon } from './icons'
import { closeMenu, openAt, partOf } from './menu'
import { metrics } from './metrics'
import { Cover } from './picture'

/** A picture with its name under it. Clicking the picture does the main thing; the name always opens the item. */
export interface CardProps {
  item: Item
  shape?: Shape
  width?: number
  title?: string
  subtitle?: string
  overview?: string
  plays?: boolean
  /** What it's among, for photos and songs that lead on to the next one. */
  context?: () => Item[]
  /** The same for a page's list, which may not all be here yet. */
  list?: PagedItems
  action?: () => void
  /** Told when it's opened or played, before that happens. */
  opened?: () => void
  extra?: Action[]
  isFromTop?: boolean
  /** Shows its name even where posters go without. */
  isNamed?: boolean
  hasMenu?: boolean
  /** The one that the page is about. */
  isCurrent?: boolean
  isRecording?: boolean
  isDim?: boolean
}

export const ProgressLine = ({ value }: { value: number }) => <span class="progress" role="img" aria-label={`${Math.round(value * 100)} percent watched`}><i style={{ width: `${Math.min(100, Math.max(0, value * 100))}%` }} /></span>

/** Opens the menu of an item with the right button, or by holding a finger on it. The click that ends a hold doesn't count. */
export function useItemMenu(open: (x: number, y: number) => void, isOn = true) {
  const hold = useRef({ timer: 0, x: 0, y: 0, isDone: false })
  const stop = () => clearTimeout(hold.current.timer)
  if (!isOn) return { swallow: () => false }
  return {
    swallow: () => { const { isDone } = hold.current; hold.current.isDone = false; return isDone },
    onContextMenu: (event: JSX.TargetedMouseEvent<HTMLElement>) => { event.preventDefault(); event.stopPropagation(); stop(); if (!hold.current.isDone) open(event.clientX, event.clientY); if (event.clientX === 0 && event.clientY === 0) { const box = event.currentTarget.getBoundingClientRect(); open(box.left + 20, box.top + 20) } },
    // Phones by Apple have no event of their own for this.
    onTouchStart: (event: JSX.TargetedTouchEvent<HTMLElement>) => { const { clientX: x, clientY: y } = event.touches[0]; stop(); hold.current = { x, y, isDone: false, timer: window.setTimeout(() => { hold.current.isDone = true; navigator.vibrate?.(8); open(x, y) }, 480) } },
    onTouchMove: (event: JSX.TargetedTouchEvent<HTMLElement>) => { const { clientX, clientY } = event.touches[0]; if (Math.hypot(clientX - hold.current.x, clientY - hold.current.y) > 9) stop() },
    onTouchEnd: (event: JSX.TargetedTouchEvent<HTMLElement>) => { stop(); if (hold.current.isDone && event.cancelable) { event.preventDefault(); setTimeout(() => { hold.current.isDone = false }, 50) } },
    onTouchCancel: stop,
  }
}

export function openItemMenu(item: Item, x: number, y: number, { plays, extra, canSelect = true }: { plays?: boolean; extra?: Action[]; canSelect?: boolean } = {}) {
  const chosen = selection.peek()
  if (chosen.length > 1 && chosen.some((one) => one.Id === item.Id)) return openAt(x, y, [partOf(selectionActions.peek())], `${chosen.length} items`)
  openAt(x, y, [partOf(actionsFor(item, { plays, extra })), ...(canSelect && !chosen.length ? [{ entries: [{ title: 'Select', run: () => toggleSelection(item) }] }] : [])], titleOf(item))
}

export function Card(card: CardProps) {
  const { item, hasMenu = true } = card, all = metrics.value, owner = client.value, look = settings.value
  const shape = card.shape ?? shapeOf(item), channel = isChannel(item), width = card.width ?? all.poster
  // "Season 1" says little by itself, so a season goes by the name of its show.
  const isSeason = item.Type === 'Season' && !!item.SeriesName
  const name = card.title ?? (isSeason ? item.SeriesName! : titleOf(item)), second = card.subtitle ?? (isSeason ? titleOf(item) : subtitleOf(item))
  const isChosen = selection.value.some((one) => one.Id === item.Id), isSelecting = hasMenu && selection.value.length > 0
  const showsName = card.isNamed || look.showsNames || shape !== 'poster' || card.overview != null
  const isMusic = isAudio(item) || item.MediaType === 'Audio', isWatched = look.showsWatchedMarks && isPlayed(item) && !isMusic && item.Type !== 'MusicAlbum' && item.Type !== 'MusicArtist'
  const progress = isMusic ? null : progressOf(item)
  const { swallow, ...holds } = useItemMenu((x, y) => openItemMenu(item, x, y, { plays: card.plays && !card.isCurrent, extra: card.extra }), hasMenu)

  const tap = (isPicture: boolean) => (event: JSX.TargetedMouseEvent<HTMLElement>) => {
    // Links open in a new tab the way they do everywhere.
    if ((event.metaKey || event.ctrlKey || event.shiftKey) && event.currentTarget instanceof HTMLAnchorElement && !isSelecting) return
    event.preventDefault()
    if (swallow()) return
    closeMenu()
    // What plays has no page to open in a tab, so there it chooses.
    if (isSelecting || (hasMenu && (event.metaKey || event.ctrlKey))) return toggleSelection(item)
    card.opened?.()
    if (isPicture && card.action) return card.action()
    if (isPicture && card.plays) return play(item)
    if (isPhoto(item)) return showPhoto(card.list?.loaded ?? card.context?.() ?? [], item, card.list?.all())
    if (isAudio(item) && card.list) return void playFrom(item, card.list)
    const context = isAudio(item) ? card.context?.() ?? [] : []
    if (context.length) return playAll(context, Math.max(0, context.findIndex((one) => one.Id === item.Id)))
    if (item.Type === 'Video' && item.ExtraType) return play(item)
    open(item)
  }
  const to = routeOf(item.Type === 'Season' && item.SeriesId ? { ...item, Id: item.SeriesId } : item), href = to && !item.ExtraType ? addressOf(to) : undefined
  const isRound = item.Type === 'MusicArtist'
  const picture = (
    <span class={`picture ${isRound ? 'round' : ''} ${isChosen ? 'chosen' : card.isCurrent ? 'current' : ''}`} style={{ aspectRatio: String(RATIOS[shape]) }}>
      <Cover item={item} art={owner && artOf(item, shape, owner, pixels(width))} hash={hashOf(item, shape)} fit={channel ? 'contain' : 'cover'} position={card.isFromTop ? 'top' : undefined} />
      {card.plays && <span class="play-mark"><Icon name="play" size={26} /></span>}
      {progress != null && <ProgressLine value={progress} />}
      {card.isRecording ? <span class="recording" role="img" aria-label="Set to record" /> : isWatched && <span class="watched"><Icon name="check" size={16} label="Watched" /></span>}
      {isSelecting && <span class={`pick ${isChosen ? 'on' : ''}`}><Icon name={isChosen ? 'checked' : 'circle'} size={29} /></span>}
    </span>
  )
  const label = card.plays ? `Play ${name}` : name
  return (
    <div class={`card ${card.isDim ? 'dim' : ''}`} style={card.width ? { width: card.width } : undefined} {...holds} onPointerEnter={() => prefetch(item)}>
      {href && !(card.plays || card.action)
        ? <a class="face" href={href} aria-label={label} draggable={false} onClick={tap(true)}>{picture}</a>
        : <button class="face" type="button" aria-label={label} aria-pressed={isSelecting ? isChosen : undefined} onClick={tap(true)}>{picture}</button>}
      {showsName && (() => {
        const words = (
          <>
            <b>{name}</b>
            {card.overview == null ? <span>{second || ' '}</span> : <span class="overview">{card.overview}</span>}
          </>
        )
        return href ? <a class="words" href={href} tabIndex={-1} draggable={false} onClick={tap(false)}>{words}</a> : <span class="words" onClick={tap(false)}>{words}</span>
      })()}
    </div>
  )
}
