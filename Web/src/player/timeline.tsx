// The line along the foot of the video, with a picture of whatever place the pointer or a finger is on.
import { signal } from '@preact/signals'
import { useEffect, useLayoutEffect, useRef, useState } from 'preact/hooks'
import type { JSX } from 'preact'
import { clock, time as timeOfDay } from '../api/format'
import { date } from '../api/item'
import { TICKS } from '../api/types'
import { change, settings } from '../state/preferences'
import { controls } from './controls'
import { engine, playback } from './playback'
import { follow, previews, type Still } from './previews'

/** Holds on to the last time shown, so that nothing jumps while the controls fade. */
const held = { position: 0, loadedTo: 0 }
function heldTimes() {
  if (controls.isVisible.value) { held.position = playback.position.value; held.loadedTo = playback.loadedTo.value }
  return held
}

export function drawStill(canvas: HTMLCanvasElement | null, still: Still | null) {
  if (!canvas || !still) return
  const width = Math.round(still.width), height = Math.round(still.height)
  if (canvas.width !== width || canvas.height !== height) { canvas.width = width; canvas.height = height }
  // One that was let go in the meantime has nothing left to draw.
  if (still.from.width) canvas.getContext('2d')!.drawImage(still.from, Math.round(still.x), Math.round(still.y), Math.floor(still.width), Math.floor(still.height), 0, 0, width, height)
}

/** The place that's reached from another by moving along the line. Past either end nothing adds up, so turning back works at once. */
export const moved = (from: number, by: number, width: number, duration: number) => (width > 0 ? Math.min(duration, Math.max(0, from + by / width * duration)) : from)

const hover = signal<number | null>(null)

export function Timeline() {
  const line = useRef<HTMLDivElement>(null), [width, setWidth] = useState(1), [dragged, setDragged] = useState<number | null>(null), drag = useRef<{ id: number; last: number; hasMoved: boolean; isTouch: boolean } | null>(null), wait = useRef(0)
  useLayoutEffect(() => {
    const watcher = new ResizeObserver(() => setWidth(line.current?.clientWidth || 1))
    watcher.observe(line.current!)
    return () => { watcher.disconnect(); clearInterval(wait.current); hover.value = null; controls.isPeeking.value = false; controls.isScrubbing.value = false }
  }, [])

  const duration = playback.duration.value, isLive = playback.isLive.value, { position, loadedTo } = heldTimes(), slide = controls.slideTime.value
  const shown = dragged ?? slide ?? position, share = isLive ? playback.programProgress.value : duration > 0 ? Math.min(1, Math.max(0, shown / duration)) : 0
  const pointer = isLive ? null : drag.current && dragged != null ? width * dragged / Math.max(1, duration) : slide != null ? width * slide / Math.max(1, duration) : hover.value
  const isActive = pointer != null, isPeeking = isActive && controls.isVisible.value
  useEffect(() => { controls.isPeeking.value = isPeeking }, [isPeeking])
  useEffect(() => {
    if (!isPeeking || !duration) return
    const film = engine.currentFilm, target = Math.max(0, Math.min(duration, pointer / width * duration))
    film?.expect(target)
    return () => film?.expect(null)
  }, [isPeeking, pointer, duration, width])

  const timeAt = (event: JSX.TargetedPointerEvent<HTMLDivElement>) => { const box = event.currentTarget.getBoundingClientRect(); return Math.min(1, Math.max(0, (event.clientX - box.left) / box.width)) * duration }
  const down = (event: JSX.TargetedPointerEvent<HTMLDivElement>) => {
    if (isLive || !duration || event.button !== 0 || drag.current) return
    event.currentTarget.setPointerCapture(event.pointerId)
    clearInterval(wait.current)
    const isTouch = event.pointerType === 'touch'
    // Only how far a finger moves counts. Where it lands doesn't, so touching the line never jumps.
    drag.current = { id: event.pointerId, last: event.clientX, hasMoved: !isTouch, isTouch }
    setDragged(isTouch ? shown : timeAt(event))
    controls.isScrubbing.value = true
  }
  const move = (event: JSX.TargetedPointerEvent<HTMLDivElement>) => {
    const now = drag.current
    if (!now) { if (event.pointerType !== 'touch') hover.value = event.clientX - event.currentTarget.getBoundingClientRect().left; return }
    if (now.id !== event.pointerId) return
    const from = dragged ?? shown, to = now.isTouch ? moved(from, event.clientX - now.last, width, duration) : timeAt(event)
    now.last = event.clientX
    if (to === from) return
    now.hasMoved = true
    setDragged(to)
    follow(to)
  }
  const up = (event: JSX.TargetedPointerEvent<HTMLDivElement>) => {
    const now = drag.current, target = dragged
    if (!now || now.id !== event.pointerId) return
    drag.current = null
    const box = event.currentTarget.getBoundingClientRect()
    hover.value = !now.isTouch && event.clientY >= box.top && event.clientY <= box.bottom ? event.clientX - box.left : null
    controls.isScrubbing.value = false
    controls.wake()
    // A finger that didn't move has nothing to go to.
    if (!now.hasMoved || target == null || event.type === 'pointercancel') return setDragged(null)
    const slack = Math.min(4, 1.5 * duration / width)
    playback.seek(target, slack)
    // It stays where it was let go until the video gets there, rather than jumping back first.
    let rounds = 0
    wait.current = window.setInterval(() => { if (++rounds > 20 || Math.abs(playback.now() - target) < 1 + slack) { clearInterval(wait.current); setDragged(null) } }, 100)
  }

  const percent = (part: number) => `${Math.min(100, Math.max(0, part * 100)).toFixed(3)}%`
  return (
    <div
      class={`timeline ${isActive ? 'active' : ''}`} ref={line} role="slider" tabIndex={0} aria-label="Position" aria-valuemin={0} aria-valuemax={Math.round(duration)} aria-valuenow={Math.round(shown)} aria-valuetext={clock(shown)}
      onPointerDown={down} onPointerMove={move} onPointerUp={up} onPointerCancel={up} onPointerLeave={() => { if (!drag.current) hover.value = null }}
    >
      <div class="track">
        {!isLive && <i class="loaded" style={{ width: percent(Math.max(share, duration ? loadedTo / duration : 0)) }} />}
        {duration > 0 && playback.segments.value.map((one) => { const start = (one.StartTicks ?? 0) / TICKS, end = (one.EndTicks ?? 0) / TICKS; return <i key={one.Id} class="segment" style={{ left: percent(start / duration), width: percent((end - start) / duration) }} /> })}
        <i class="played" style={{ width: percent(share) }} />
        {duration > 0 && playback.chapters.value.slice(1).map((one, i) => { const start = (one.StartPositionTicks ?? 0) / TICKS; return start < duration && <i key={i} class="chapter" style={{ left: percent(start / duration) }} /> })}
      </div>
      {isActive && duration > 0 && !controls.tray.value && <Peek x={pointer} width={width} duration={duration} />}
    </div>
  )
}

function Peek({ x, width, duration }: { x: number; width: number; duration: number }) {
  const picture = useRef<HTMLCanvasElement>(null), [has, setHas] = useState(false), time = Math.min(1, Math.max(0, x / width)) * duration, second = Math.floor(time), source = previews.value
  useLayoutEffect(() => {
    if (!source) return setHas(false)
    let isOver = false
    const near = source.nearest(time)
    if (near) { drawStill(picture.current, near); setHas(true) }
    source.at(time).then((still) => { if (!isOver && still) { drawStill(picture.current, still); setHas(true) } })
    return () => { isOver = true }
  }, [second, source])
  const frame = Math.min(240, Math.max(160, width * 0.27)), chapters = playback.chapters.value, chapter = chapters.length > 1 ? chapters.findLast((one) => (one.StartPositionTicks ?? 0) / TICKS <= time)?.Name : undefined
  return (
    <div class="peek" style={{ width: frame, left: Math.min(Math.max(0, x - frame / 2), Math.max(0, width - frame)) }}>
      {source && <canvas ref={picture} class={has ? '' : 'absent'} style={{ width: frame, height: frame / source.aspect }} />}
      {chapter && <span class="name">{chapter}</span>}
      <span class="time">{clock(time)}</span>
    </div>
  )
}

export function PlayerClock() {
  const { position } = heldTimes(), duration = playback.duration.value, end = date(playback.program.value?.EndDate)
  const text = playback.isLive.value ? (end ? `Live, until ${timeOfDay(end)}` : 'Live') : `${clock(position)} / ${settings.value.showsRemainingTime ? `−${clock(Math.max(0, duration - position))}` : clock(duration)}`
  return <button type="button" class="player-clock" title="Show the time left" onClick={() => change({ showsRemainingTime: !settings.value.showsRemainingTime })}>{text}</button>
}
