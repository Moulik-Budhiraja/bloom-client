// The video, and what lies over it.
import { signal } from '@preact/signals'
import { useEffect, useLayoutEffect, useRef } from 'preact/hooks'
import type { ComponentChildren } from 'preact'
import { isChannel, title } from '../api/item'
import type { Item, Segment } from '../api/types'
import { client } from '../state/accounts'
import { canHover, isIPhone } from '../state/device'
import { settings } from '../state/preferences'
import { hashOf, pixels, wide } from '../ui/art'
import { Icon } from '../ui/icons'
import { takeKeys } from '../ui/keys'
import { metrics } from '../ui/metrics'
import { Picture, useArt } from '../ui/picture'
import { IconButton, SolidButton, Spinner, TextOption, usePresence } from '../ui/pieces'
import { VolumeControl } from '../ui/scrubber'
import { CaptionLayer } from './captions'
import { close, controls, isAboutTracks, pressKey, type Tray } from './controls'
import { engine, playback } from './playback'
import { Stats } from './stats'
import { sync } from './syncplay'
import { PlayerClock, Timeline } from './timeline'
import { followFingers } from './touch'
import { TrayView } from './tray'

const isTouch = !canHover

export function PlayerView() {
  const player = useRef<HTMLDivElement>(null), stage = useRef<HTMLDivElement>(null), surface = useRef<HTMLDivElement>(null), hud = useRef<HTMLDivElement>(null)
  useLayoutEffect(() => {
    stage.current!.prepend(engine.video)
    controls.isLocked.value = false
    controls.reset()
    controls.watchBusy(() => !!hud.current?.querySelector('.edges > .foot:hover, :focus-visible') && !isTouch)
    const stops = [followFingers(surface.current!), ]
    return () => { for (const stop of stops) stop(); controls.watchBusy(() => false); engine.video.remove() }
  }, [])
  // While it plays in the small window the keys belong to the pages.
  useLayoutEffect(() => (playback.showsPlayer.value ? takeKeys(pressKey) : undefined), [playback.showsPlayer.value])
  const key = playback.entry.value?.key, isPaused = playback.isPaused.value
  useEffect(() => { controls.reset() }, [key])
  useEffect(() => { if (isPaused) controls.paused() }, [isPaused])
  const isAsking = !!playback.error.value || playback.asksStillWatching.value, isVisible = controls.isVisible.value, tray = controls.tray.value, isOn = playback.showsPlayer.value

  // The first click plays or pauses at once, and the second one of a double click puts it back as it was. In a group that would stop everyone for a moment, so there it waits for the second one first.
  const wasPaused = useRef(false), single = useRef(0)
  useLayoutEffect(() => () => clearTimeout(single.current), [key, isOn])
  const click = (event: MouseEvent) => {
    if (isTouch || (event as PointerEvent).pointerType === 'touch') return
    if (tray) return controls.close()
    if (isAsking) return
    clearTimeout(single.current)
    const isSecond = event.detail % 2 === 0
    if (isSecond) playback.toggleFullScreen(); else controls.wake()
    if (sync.isShared.value && !playback.isBlocked.value) { if (!isSecond) single.current = window.setTimeout(playback.toggle, 280); return }
    if (!isSecond) { wasPaused.current = playback.isPaused.value; playback.toggle() } else if (wasPaused.current) playback.pause(); else playback.resume()
  }
  return (
    <div class={`player ${isVisible ? '' : 'quiet'} ${isOn ? '' : 'away'} fit-${playback.fit.value}`} ref={player} inert={!isOn} onPointerMove={(event) => { if (event.pointerType === 'mouse' && (event.movementX || event.movementY)) controls.wake() }}>
      <div class="stage" ref={stage} />
      <FirstArt />
      {wireless.value && <p class="elsewhere">Playing over AirPlay</p>}
      <div class="shades" aria-hidden><i class="above" /><i class="below" /><i class={`behind-tray ${tray ? 'on' : ''}`} style={{ height: Math.min(metrics.value.height, controls.trayHeight.value + 340) }} /></div>
      <CaptionLayer />
      <div class="surface" ref={surface} onClick={click} />
      <Waiting />
      <Flash />
      {controls.showsStats.value && !(metrics.value.height < 500 && tray && isVisible) && <Stats />}
      {playback.error.value && <Question text={playback.error.value}><SolidButton title="Try again" onClick={() => playback.reload()} /><TextOption title="Close" dim={0.85} onClick={close} /></Question>}
      {playback.asksStillWatching.value && <Question text="Still watching?" isLarge><SolidButton title="Keep watching" icon="play" onClick={playback.keepWatching} /><TextOption title="Stop" dim={0.85} onClick={close} /></Question>}
      <Offers />
      <div class="hud" ref={hud} inert={!isVisible}>
        {isTouch && !isAsking && <Transport isShown={!tray && !controls.isScrubbing.value} />}
        <div class="edges"><Head />
          <div class="foot">
            <TrayHolder tray={tray} />
            <Timeline />
            <Buttons tray={tray} />
          </div>
        </div>
      </div>
    </div>
  )
}

/** The title's own art, dimmed, until the first frame. */
function FirstArt() {
  const item = playback.item.value ?? playback.entry.value?.item, owner = client.value, isOn = !playback.hasStarted.value && !playback.hasPicture.value && !playback.error.value, { isThere, isShown } = usePresence(isOn)
  const { url } = useArt(item && owner && !isChannel(item) ? wide(item, owner, pixels(innerWidth)) : null)
  return isThere ? <div class={`first-art ${isShown || !playback.hasPicture.value ? 'on' : ''}`} aria-hidden>{url && item && <Picture url={url} hash={hashOf(item, 'wide')} isEager />}</div> : null
}

function Waiting() {
  const isOn = playback.isBuffering.value && !playback.error.value && !playback.asksStillWatching.value, { isThere, isShown } = usePresence(isOn)
  // The browser wants a touch before it plays.
  if (playback.isBlocked.value) return <div class="middle on"><button type="button" class="start" aria-label="Play" onClick={playback.resume}><Icon name="play" size={64} /></button></div>
  return isThere ? <div class={`middle ${isShown ? 'on' : ''}`}><Spinner size={44} /></div> : null
}

function Flash() {
  const now = controls.flashed.value
  return now && (!controls.isVisible.value || now.side) ? <div class={`flash ${now.side ?? ''} ${now.isOn ? 'on' : ''}`} role="status"><span>{now.text}</span></div> : null
}

const Question = ({ text, isLarge = false, children }: { text: string; isLarge?: boolean; children: ComponentChildren }) => <div class={`question ${isLarge ? 'large' : ''}`} role="alertdialog" aria-label={text}><p>{text}</p><div>{children}</div></div>

/** The options slide up over the line, and what they need is what the shade and the subtitles go by. */
function TrayHolder({ tray }: { tray: Tray | null }) {
  const { isThere, isShown } = usePresence(!!tray, 180), last = useRef<Tray>('tracks'), holder = useRef<HTMLDivElement>(null)
  if (tray) last.current = tray
  // The edge fades where there's more below it.
  const look = () => { const now = holder.current; if (now) now.style.setProperty('--more', now.scrollTop + now.clientHeight < now.scrollHeight - 4 ? '1' : '0') }
  useLayoutEffect(() => {
    if (!holder.current) return
    const watcher = new ResizeObserver(() => { controls.trayHeight.value = (holder.current?.offsetHeight ?? 0) + 130; look() })
    watcher.observe(holder.current)
    if (holder.current.firstElementChild) watcher.observe(holder.current.firstElementChild)
    return () => watcher.disconnect()
  }, [isThere, last.current])
  return isThere ? <div class={`tray ${isShown ? 'on' : ''}`} ref={holder} inert={!tray} onScroll={look}><TrayView key={last.current} tray={last.current} /></div> : null
}

// MARK: Buttons

/** The big buttons in the middle of the picture, where thumbs reach from either side. */
function Transport({ isShown }: { isShown: boolean }) {
  const { width, height } = metrics.value, scale = Math.min(width, height) < 500 ? 1 : 1.3, { skipBack, skipForward } = settings.value, isLive = playback.isLive.value
  const skip = (seconds: number) => () => { playback.skip(seconds); controls.wake() }
  return (
    <div class={`transport ${isShown ? '' : 'absent'}`}>
      {!isLive && <IconButton icon="rewind" seconds={skipBack} label={`Back ${skipBack} seconds`} size={42 * scale} box={64 * scale} onClick={skip(-skipBack)} />}
      <IconButton icon={playback.offersPlay.value ? 'play' : 'pause'} label={playback.offersPlay.value ? 'Play' : 'Pause'} size={46 * scale} box={92 * scale} class={`center ${playback.isBuffering.value || playback.isBlocked.value ? 'absent' : ''}`} onClick={() => { playback.toggle(); controls.wake() }} />
      {!isLive && <IconButton icon="ahead" seconds={skipForward} label={`Forward ${skipForward} seconds`} size={42 * scale} box={64 * scale} onClick={skip(skipForward)} />}
    </div>
  )
}

/** Whether there's anything to send the picture to, and whether it's there now. */
const canAirPlay = signal(false), wireless = signal(false)
{
  const video = engine.video as any
  if ('WebKitPlaybackTargetAvailabilityEvent' in globalThis) {
    engine.video.addEventListener('webkitplaybacktargetavailabilitychanged', (event: any) => { canAirPlay.value = event.availability === 'available' })
    engine.video.addEventListener('webkitcurrentplaybacktargetiswirelesschanged', () => { wireless.value = video.webkitCurrentPlaybackTargetIsWireless === true })
  }
}

function Head() {
  const item = playback.item.value ?? playback.entry.value?.item, size = Math.min(25, Math.max(18, metrics.value.width * 0.013))
  const about = !item ? '' : item.Type === 'Episode' ? [item.SeriesName, item.ParentIndexNumber == null ? null : item.ParentIndexNumber === 0 ? 'special' : `season ${item.ParentIndexNumber}`, item.IndexNumber == null ? null : `episode ${item.IndexNumber}`].filter(Boolean).join(', ') : playback.program.value?.Name ?? ''
  return (
    <header class="head">
      <h1 aria-label={item ? title(item) : ''} style={{ fontSize: size }}>
        <button type="button" class="leave" aria-label="Back" title="Back" onClick={close}>
          <span class="icon-button"><Icon name="back" size={26} /></span>
          <span class={`name ${metrics.value.width < 500 ? 'narrow' : ''}`}><b>{item ? title(item) : ''}</b>{about && <span>{about}</span>}</span>
        </button>
      </h1>
      {sync.isActive.value && <span class="together">{sync.isWaiting.value ? 'Waiting for everyone' : `Watching together, ${sync.participants.value.length}`}</span>}
      {canAirPlay.value && <IconButton icon="airplay" label="AirPlay" size={24} isOn={wireless.value} onClick={() => (engine.video as any).webkitShowPlaybackTargetPicker()} />}
      {playback.canBeSmall() && <IconButton icon="small" label="Picture in picture" size={24} onClick={playback.toggleSmall} />}
    </header>
  )
}

function Buttons({ tray }: { tray: Tray | null }) {
  const { width } = metrics.value, box = Math.min(60, Math.max(46, width * 0.029)), size = Math.min(36, Math.max(27, width * 0.017)), { volume, muted } = settings.value
  const prevItem = playback.hasPrevious.value ? playback.queue.value[playback.index.value - 1]?.item : undefined
  const nextItem = playback.nextEntry.value?.item
  const warm = (target?: Item) => (!target ? {} : {
    onPointerEnter: (event: PointerEvent) => { if (event.pointerType === 'mouse') playback.getReady(target, !playback.isSmall.peek(), true) },
    onPointerDown: () => playback.getReady(target, !playback.isSmall.peek(), true),
  })
  const previous = playback.hasPrevious.value && <IconButton icon="previous" label="Previous" size={size} box={box} {...warm(prevItem)} onClick={() => { playback.goPrevious(); controls.wake() }} />, next = playback.hasNext.value && <IconButton icon="next" label="Next" size={size} box={box} {...warm(nextItem)} onClick={playback.next} />
  // An iPhone only fills its screen with its own player, which a page added to the Home Screen doesn't need.
  const canFill = playback.canFillScreen() || (isIPhone && !matchMedia('(display-mode: standalone)').matches)
  return (
    <div class="buttons">
      {!isTouch && <IconButton icon={playback.offersPlay.value ? 'play' : 'pause'} label={playback.offersPlay.value ? 'Play' : 'Pause'} size={size * 1.24} box={box + 6} onClick={playback.toggle} />}
      {!isTouch && previous}{!isTouch && next}
      {!isTouch && playback.canSetVolume && <VolumeControl volume={volume} isMuted={muted} size={size} box={box} showsSlider={width > 1000} onChange={playback.setVolume} onMute={() => playback.setMuted(!muted)} />}
      <PlayerClock />
      <span class="space" />
      {/* An upright phone only has room for the next one. The one before is in the list of episodes. */}
      {isTouch && width >= 500 && previous}{isTouch && next}
      <IconButton icon="stack" label={playback.isLive.value ? 'Channels' : 'Episodes and chapters'} size={size} box={box} isOn={tray === 'browse'} onClick={() => controls.toggle('browse')} />
      <IconButton icon="subtitles" label="Audio and subtitles" size={size} box={box} isOn={isAboutTracks(tray)} onClick={() => controls.toggle(isAboutTracks(tray) ? tray! : 'tracks')} />
      <IconButton icon="more" label="More" size={size} box={box} isOn={tray === 'more'} onClick={() => controls.toggle('more')} />
      {canFill && <IconButton icon={playback.isFullScreen.value ? 'unfill' : 'fill'} label="Full screen" size={size} box={box} onClick={playback.toggleFullScreen} />}
    </div>
  )
}

// MARK: Offers over the picture

const SKIPS: Record<string, string> = { Intro: 'Skip intro', Recap: 'Skip recap', Outro: 'Skip credits', Preview: 'Skip preview', Commercial: 'Skip ad' }
function Offers() {
  const next = playback.showsUpNext.value ? playback.nextEntry.value?.item : undefined, segment = playback.currentSegment.value, last = useRef<{ next?: Item; segment?: Segment | null }>({}), isOn = !!next || !!segment, { isThere, isShown } = usePresence(isOn, 300)
  if (isOn) last.current = { next, segment }
  if (!isThere) return null
  const one = last.current
  return (
    <div class={`offers ${isShown ? 'on' : ''} ${controls.tray.value ? 'covered' : ''}`} inert={!isOn || !!controls.tray.value}>
      {one.next ? <UpNext next={one.next} /> : <SolidButton title={SKIPS[one.segment?.Type ?? ''] ?? 'Skip'} onClick={playback.skipSegment} />}
    </div>
  )
}

function UpNext({ next }: { next: Item }) {
  const { width, height } = metrics.value, owner = client.value, name = `${next.IndexNumber != null ? `${next.IndexNumber}. ` : ''}${title(next)}`, left = useRef(0), { url } = useArt(owner ? wide(next, owner, 600) : null)
  // While it fades out, the next one has begun already.
  if (playback.showsUpNext.value) left.current = Math.ceil(Math.max(0, playback.duration.value - playback.position.value))
  const answers = <div class="answers"><SolidButton title="Play now" icon="play" onClick={playback.next} /><TextOption title="Dismiss" dim={0.85} onClick={() => { playback.dismissedUpNext.value = true }} /></div>
  return (
    <div class={`up-next ${height < 500 ? 'line' : ''}`}>
      <div class="about"><span>Next in {left.current}s</span><b>{name}</b>{height >= 500 && answers}</div>
      {height < 500 ? answers : Math.min(width, height) > 500 && url && <button type="button" class="still" aria-label={`Play ${name}`} onClick={playback.next}><Picture url={url} hash={hashOf(next, 'wide')} /></button>}
    </div>
  )
}
