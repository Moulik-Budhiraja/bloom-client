import type { ComponentChildren, JSX } from 'preact'
import { useRef, useState } from 'preact/hooks'
import { clock } from '../api/format'
import { IconButton } from './pieces'

const within = (value: number, most: number) => Math.min(most, Math.max(0, value))

interface SlideProps { class: string; label: string; text: string; value: number; max: number; /** Told how far along the line the pointer is, from 0 to 1. */ onSlide: (share: number) => void; onDrop?: () => void; onCancel?: () => void; /** The arrow keys, as 1 or -1. */ onStep: (direction: 1 | -1) => void; onEnd: (isLast: boolean) => void; children: ComponentChildren }
/** A line that follows a finger or the mouse from the moment it's pressed. */
function Slide({ class: name, label, text, value, max, onSlide, onDrop, onCancel, onStep, onEnd, children }: SlideProps) {
  const pointer = useRef<number | null>(null)
  const slide = (event: JSX.TargetedPointerEvent<HTMLDivElement>) => { const box = event.currentTarget.getBoundingClientRect(); onSlide(within((event.clientX - box.left) / Math.max(1, box.width), 1)) }
  const isMine = (event: PointerEvent) => pointer.current === event.pointerId
  return (
    <div
      class={name} role="slider" tabIndex={0} aria-label={label} aria-valuemin={0} aria-valuemax={Math.round(max)} aria-valuenow={Math.round(value)} aria-valuetext={text}
      onPointerDown={(event) => { if (event.button || pointer.current !== null) return; pointer.current = event.pointerId; event.currentTarget.setPointerCapture(event.pointerId); slide(event) }}
      onPointerMove={(event) => { if (isMine(event)) slide(event) }}
      onPointerUp={(event) => { if (!isMine(event)) return; pointer.current = null; onDrop?.() }}
      onPointerCancel={(event) => { if (!isMine(event)) return; pointer.current = null; onCancel?.() }}
      onKeyDown={(event) => {
        if (event.metaKey || event.ctrlKey || event.altKey) return
        if (event.key === 'ArrowRight' || event.key === 'ArrowUp') onStep(1); else if (event.key === 'ArrowLeft' || event.key === 'ArrowDown') onStep(-1)
        else if (event.key === 'Home' || event.key === 'End') onEnd(event.key === 'End'); else return
        event.preventDefault()
        event.stopPropagation()
      }}
    >
      {children}
    </div>
  )
}

/** The time, a line to drag, and the length. */
export function Scrubber({ position, duration, showsTimes = true, onSeek }: { position: number; duration: number; showsTimes?: boolean; onSeek: (time: number) => void }) {
  const [dragged, setDragged] = useState<number | null>(null), latest = useRef<number | null>(null), shown = dragged ?? position
  const drag = (time: number | null) => { latest.current = time; setDragged(time) }
  return (
    <div class="scrubber">
      {showsTimes && <span>{clock(shown)}</span>}
      <Slide
        class={`scrub-line ${dragged !== null ? 'held' : ''}`} label="Position" text={clock(shown)} value={shown} max={duration} onSlide={(share) => drag(share * duration)}
        onDrop={() => { const time = latest.current; if (time !== null && duration > 0) onSeek(time); drag(null) }} onCancel={() => drag(null)} onStep={(direction) => onSeek(within(position + 10 * direction, duration))} onEnd={(isLast) => onSeek(isLast ? duration : 0)}
      >
        <i><b style={{ width: `${duration > 0 ? within(shown / duration, 1) * 100 : 0}%` }} /></i>
      </Slide>
      {showsTimes && <span>{clock(duration)}</span>}
    </div>
  )
}

/** How loud it is, from 0 to 100, with a button that turns the sound off. */
export function VolumeControl({ volume, isMuted, size = 23, box = 40, showsSlider = true, onChange, onMute }: { volume: number; isMuted: boolean; size?: number; box?: number; showsSlider?: boolean; onChange: (volume: number) => void; onMute: () => void }) {
  const share = isMuted ? 0 : within(volume / 100, 1)
  return (
    <div class="volume">
      <IconButton icon={isMuted || volume === 0 ? 'muted' : volume < 40 ? 'quiet' : 'volume'} label={isMuted ? 'Unmute' : 'Mute'} size={size} box={box} onClick={onMute} />
      {showsSlider && (
        <Slide class="volume-line" label="Volume" text={`${Math.round(volume)} percent`} value={volume} max={100} onSlide={(now) => onChange(now * 100)} onStep={(direction) => onChange(within(volume + 5 * direction, 100))} onEnd={(isLast) => onChange(isLast ? 100 : 0)}>
          <i><b style={{ width: `${share * 100}%` }} /></i><em style={{ left: `calc((100% - 13px) * ${share})` }} />
        </Slide>
      )}
    </div>
  )
}
