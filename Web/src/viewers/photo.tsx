import { useLayoutEffect, useRef, useState } from 'preact/hooks'
import { date, title } from '../api/item'
import { longDate } from '../api/format'
import type { Item } from '../api/types'
import { client } from '../state/accounts'
import { fileOf, savedFile } from '../state/downloads'
import { closePhoto, isFavorite, photo, setFavorite } from '../state/app'
import { canHover } from '../state/device'
import { playback } from '../player/playback'
import { ahead } from '../ui/ahead'
import { pixels } from '../ui/art'
import { isCompact, metrics } from '../ui/metrics'
import { nextSlide } from './slideshow'
import { Picture } from '../ui/picture'
import { IconButton } from '../ui/pieces'
import { Viewer, ViewerBar } from './frame'
import { Zoomable } from './zoom'

const number = (value: number, most: number) => value.toLocaleString([], { maximumFractionDigits: most })
export function detailsOf(item: Item): string {
  const taken = date(item.PremiereDate), exposure = item.ExposureTime
  return [
    taken && longDate(taken), item.CameraModel, item.Aperture != null && `f/${number(item.Aperture, 1)}`,
    exposure != null && (exposure > 0 && exposure < 1 ? `1/${Math.round(1 / exposure)} s` : `${number(exposure, 6)} s`), item.IsoSpeedRating != null && `ISO ${item.IsoSpeedRating}`,
  ].filter(Boolean).join(' · ')
}

export function PhotoViewer() {
  // The last one stays for as long as it takes to fade away.
  const shown = useRef(photo.value!), last = useRef<{ item: Item; seconds: number } | null>(null), [, redraw] = useState(0)
  const { items, index } = (photo.value ?? shown.current), item = items[index], seconds = useRef(0.3), owner = client.value
  if (items[index].Id !== shown.current.items[shown.current.index].Id) last.current = { item: shown.current.items[shown.current.index], seconds: seconds.current }
  shown.current = { items, index }
  useLayoutEffect(() => { if (!last.current) return; const timer = setTimeout(() => { last.current = null; redraw((n) => n + 1) }, last.current.seconds * 1000 + 40); return () => clearTimeout(timer) }, [item.Id])

  const [isOn, setOn] = useState(true), hiding = useRef(0)
  const wake = () => { setOn(true); clearTimeout(hiding.current); hiding.current = window.setTimeout(() => setOn(false), 2500) }
  useLayoutEffect(() => { wake(); return () => clearTimeout(hiding.current) }, [])

  const goTo = (next: number, pace = 0.3) => { if (!items[next]) return; seconds.current = pace; photo.value = { items, index: next } }
  const [isPlaying, setPlaying] = useState(false), [zoomed, setZoomed] = useState(false)
  const { width, height } = metrics.value
  const fitting = (one: Item) => pixels(Math.min(width, height * (one.PrimaryImageAspectRatio || Infinity)))
  const saved = useRef(new Map<string, string>()).current
  const address = (one: Item, size = fitting(one)) => saved.get(one.Id) ?? (owner && owner.imageUrl(one.Id, 'Primary', one.ImageTags?.Primary, size))
  const [ready, setReady] = useState(''), [attempt, retry] = useState(0)
  const canFetch = !ahead.mayCost && !playback.isVideo.value
  const nearby = canFetch && !isPlaying && ready === item.Id ? [items[index + 1], items[index - 1]].filter(Boolean) : []
  useLayoutEffect(() => () => { for (const url of saved.values()) URL.revokeObjectURL(url); saved.clear() }, [owner])
  useLayoutEffect(() => {
    if (!owner) return
    const stop = new AbortController(), { signal } = stop
    const current = () => !signal.aborted && owner === client.peek()
    const local = async (one: Item) => {
      const entry = savedFile(owner, one.Id)
      if (!entry || saved.has(one.Id)) return
      const file = await fileOf(entry).catch(() => null)
      if (file && current()) { saved.set(one.Id, URL.createObjectURL(file)); redraw((n) => n + 1) }
    }
    for (const [id, url] of saved) {
      if ([item, last.current?.item, items[index + 1], items[index - 1]].some((one) => one?.Id === id)) continue
      URL.revokeObjectURL(url)
      saved.delete(id)
    }
    local(item)
    if (isPlaying) {
      const image = new Image()
      const load = async (at: number) => {
        const one = items[at]
        await local(one)
        if (!current()) return false
        image.src = address(one)!
        const timer = setTimeout(() => image.removeAttribute('src'), 15000)
        try { await image.decode(); return true }
        catch { return false }
        finally { clearTimeout(timer) }
      }
      nextSlide(index, items.length, load, signal).then((next) => { if (current() && next != null) goTo(next, next ? 0.3 : 0.4) })
      signal.addEventListener('abort', () => image.removeAttribute('src'))
    }
    return () => stop.abort()
  }, [index, items, owner, isPlaying, width, height])
  const retryTimer = useRef(0), delay = useRef(2000)
  useLayoutEffect(() => {
    delay.current = 2000
    return () => clearTimeout(retryTimer.current)
  }, [item.Id, owner])
  const failed = () => {
    clearTimeout(retryTimer.current)
    retryTimer.current = window.setTimeout(() => retry((n) => n + 1), delay.current)
    delay.current = Math.min(60000, delay.current * 2)
  }
  const details = detailsOf(item), favorite = isFavorite(item)
  const onKey = (event: KeyboardEvent) => {
    if (event.key === 'Escape') closePhoto()
    else if (event.key === 'ArrowRight' || event.key === ' ') goTo(index + 1, 0.25)
    else if (event.key === 'ArrowLeft') goTo(index - 1, 0.25)
    else return false
    return true
  }
  return (
    <Viewer label={title(item)} class={`photo-viewer ${isOn ? '' : 'quiet'}`} onKey={onKey} onMove={(event) => { if (event.pointerType === 'mouse') wake() }} onFocus={wake}>
      {/* On a touch screen a tap shows or puts away what's over the picture. With a mouse, moving it does. */}
      <Zoomable page={item.Id} onZoom={setZoomed} onTurn={(by) => goTo(index + by)} onDismiss={closePhoto} onTap={(_, isTouch) => { if (!isTouch) return; if (isOn) { clearTimeout(hiding.current); setOn(false) } else wake() }}>
        {[...(last.current ? [last.current.item] : []), item].map((one) => (
          <div key={one.Id} class={`photo ${one === item ? '' : 'leaving'}`} style={{ animationDuration: `${last.current?.seconds ?? 0.3}s` }} role={one === item ? 'img' : undefined} aria-label={one === item ? title(one) : undefined}><Picture key={attempt} url={address(one, zoomed ? 3840 : fitting(one))} first={address(one, zoomed ? fitting(one) : Math.min(900, fitting(one)))} fit="contain" isEager
            onFailure={one === item ? failed : undefined} onReady={one === item ? () => { clearTimeout(retryTimer.current); setReady(one.Id) } : undefined} /></div>
        ))}
        {nearby.map((one) => <img key={`${one.Id} next`} class="ahead" src={address(one) ?? undefined} alt="" aria-hidden decoding="async" />)}
      </Zoomable>
      <div class="over">
        <ViewerBar title={title(item)} onBack={closePhoto}>
          {details && !isCompact.value && <p class="taken">{details}</p>}
          <span class="space" />
          {items.length > 1 && <span class="count numbers">{index + 1} of {items.length}</span>}
          {items.length > 1 && <IconButton icon={isPlaying ? 'pause' : 'play'} label={isPlaying ? 'Stop the slideshow' : 'Slideshow'} size={22} onClick={() => setPlaying(!isPlaying)} />}
          <IconButton icon={favorite ? 'heartFilled' : 'heart'} label="Favorite" size={23} isOn={favorite} onClick={() => setFavorite(!favorite, item)} />
        </ViewerBar>
        {canHover && items.length > 1 && (
          <div class="sides">
            <span class={index > 0 ? '' : 'absent'}><IconButton icon="back" label="Previous" size={34} box={64} onClick={() => goTo(index - 1)} /></span>
            <span class={index < items.length - 1 ? '' : 'absent'}><IconButton icon="forward" label="Next" size={34} box={64} onClick={() => goTo(index + 1)} /></span>
          </div>
        )}
        {details && isCompact.value && <p class="taken">{details}</p>}
      </div>
    </Viewer>
  )
}
