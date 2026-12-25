// What's playing, at the foot of every page. It also controls another device when one is chosen.
import { useEffect, useRef, useState } from 'preact/hooks'
import { artistLine, runtime, title } from '../api/item'
import { TICKS, type Item, type RemoteSession } from '../api/types'
import { playback } from '../player/playback'
import '../player/now-playing'
import { client } from '../state/accounts'
import { devices, go, isCovered, isImmersive } from '../state/app'
import { settings } from '../state/preferences'
import { hashOf } from '../state/router'
import { pixels, poster, wide } from './art'
import { showsFooter } from './bar'
import { isCompact, metrics } from './metrics'
import { Cover, Picture, useArt } from './picture'
import { IconButton, TextOption, usePresence } from './pieces'
import { Scrubber, VolumeControl } from './scrubber'

export function PlayingBar() {
  const isOn = showsFooter(), target = devices.target.value, item = playback.item.value ?? playback.entry.value?.item, { isThere, isShown } = usePresence(isOn, 300)
  // While it goes away it still shows what was on.
  const last = useRef<{ target: RemoteSession | null; item?: Item }>({ target: null })
  if (isOn) last.current = { target, item }
  if (!isThere) return null
  const now = last.current, state = `${isShown ? 'on' : ''} ${isImmersive.value ? 'low' : ''} ${now.target ? 'remote' : ''}`
  return (
    <>
      <div class={`playing-glass ${state}`} />
      <section class={`playing-bar ${state}`} aria-label={now.target ? 'Remote control' : 'Now playing'} inert={!isOn || isCovered.value}>
        {now.target ? <RemoteBar key="remote" session={now.target} /> : now.item && <MusicBar key="music" item={now.item} />}
      </section>
    </>
  )
}

/** Whether to offer Play. Between two songs nothing plays either, but nobody has paused it. */
export const isHalted = () => playback.isPaused.value && (!playback.isPreparing.value || playback.isHeld.value)
export const isAudiobook = () => playback.entry.value?.item.Type === 'AudioBook'
export const togglePlay = () => (isHalted() ? playback.resume() : playback.pause())

/** Where the song is, which changes several times a second. */
export function SongScrubber() {
  const last = useRef({ position: 0, duration: 0 })
  if (playback.isActive.value) last.current = { position: playback.position.value, duration: playback.duration.value }
  return <Scrubber {...last.current} onSeek={playback.seek} />
}

function MusicBar({ item }: { item: Item }) {
  const compact = isCompact.value, owner = client.value, { skipBack, skipForward, volume, muted } = settings.value, isBook = isAudiobook(), halted = isHalted()
  return (
    <>
      <a class="playing-song" href={hashOf({ page: 'playing' })} title="Now playing" draggable={false} onClick={(event) => { if (event.metaKey || event.ctrlKey || event.shiftKey) return; event.preventDefault(); go({ page: 'playing' }) }}>
        <span class="playing-art"><Cover item={item} art={owner && poster(item, owner, pixels(52))} isEager /></span>
        <span class="playing-words"><b>{title(item)}</b><span>{artistLine(item)}</span></span>
      </a>
      <div class="playing-buttons">
        {isBook ? <IconButton icon="rewind" label={`Back ${skipBack} seconds`} size={26} seconds={skipBack} onClick={() => playback.skip(-skipBack)} /> : !compact && <IconButton icon="previous" label="Previous" size={26} onClick={playback.previous} />}
        <IconButton icon={halted ? 'play' : 'pause'} label={halted ? 'Play' : 'Pause'} size={32} box={46} onClick={togglePlay} />
        {isBook ? <IconButton icon="ahead" label={`Forward ${skipForward} seconds`} size={26} seconds={skipForward} onClick={() => playback.skip(skipForward)} /> : <IconButton icon="next" label="Next" size={26} onClick={playback.next} />}
      </div>
      {!compact && <SongScrubber />}
      {playback.canSetVolume && metrics.value.width > 1000 && <VolumeControl volume={volume} isMuted={muted} size={24} onChange={playback.setVolume} onMute={() => playback.setMuted(!muted)} />}
      <IconButton icon="close" label="Stop" size={22} class="playing-close" onClick={playback.stop} />
    </>
  )
}

/** What was just chosen, until the other device says something new. It does so every ten seconds. What's chosen for one song says nothing about the next. */
function useHeld<T>(now: T, song?: string): [T, (value: T) => void] {
  const [held, setHeld] = useState<{ value: T; over: T; song?: string } | null>(null), isNews = held && (held.over !== now || held.song !== song)
  useEffect(() => {
    if (isNews) return setHeld(null)
    const timer = held && setTimeout(() => setHeld(null), 12_000)
    return () => { if (timer) clearTimeout(timer) }
  }, [held, isNews])
  return [held && !isNews ? held.value : now, (value) => setHeld({ value, over: now, song })]
}

function RemoteBar({ session }: { session: RemoteSession }) {
  const compact = isCompact.value, owner = client.value, item = session.NowPlayingItem, state = session.PlayState, isPaused = state?.IsPaused === true, { url } = useArt(item && owner && !compact ? wide(item, owner, 240) : null)
  const [position, holdPosition] = useHeld((state?.PositionTicks ?? 0) / TICKS, item?.Id), [volume, holdVolume] = useHeld(state?.VolumeLevel), [isMuted, holdMuted] = useHeld(state?.IsMuted === true)
  const waiting = useRef<{ timer: number; volume: number }>({ timer: 0, volume: 0 })
  const setVolume = (now: number) => {
    holdVolume(now)
    if (now > 0) holdMuted(false)
    // The pointer moves far more often than the other device can follow.
    waiting.current.volume = now
    waiting.current.timer ||= window.setTimeout(() => { waiting.current.timer = 0; devices.setVolume(waiting.current.volume) }, 120)
  }
  const words = <span class="playing-words"><b>{item ? title(item) : 'Nothing playing'}</b><span>On {session.DeviceName ?? session.Client ?? 'another device'}</span></span>
  const buttons = item && (
    <div class="playing-buttons">
      <IconButton icon="previous" label="Previous" size={26} onClick={() => devices.command('PreviousTrack')} />
      <IconButton icon={isPaused ? 'play' : 'pause'} label={isPaused ? 'Play' : 'Pause'} size={32} box={46} onClick={() => devices.command('PlayPause')} />
      <IconButton icon="next" label="Next" size={26} onClick={() => devices.command('NextTrack')} />
      <IconButton icon="stop" label="Stop" size={25} onClick={() => devices.command('Stop')} />
    </div>
  )
  const scrubber = item && <Scrubber position={position} duration={runtime(item)} onSeek={(time) => { holdPosition(time); devices.command('Seek', time) }} />
  if (compact) {
    return (
      <>
        <div class="playing-line">{words}{buttons}<IconButton icon="close" label="Disconnect" size={22} class="playing-close" onClick={() => devices.choose(null)} /></div>
        {scrubber}
      </>
    )
  }
  return (
    <>
      <div class="playing-title">{url && <span class="playing-still"><Picture url={url} isEager /></span>}{words}</div>
      {item ? (
        <>
          {buttons}{scrubber}
          {volume != null && <VolumeControl volume={volume} isMuted={isMuted} size={24} onChange={setVolume} onMute={() => { holdMuted(!isMuted); if (session.Id) owner?.sendCommand('ToggleMute', session.Id).catch(() => {}) }} />}
        </>
      ) : <span class="playing-gap" />}
      <TextOption title="Disconnect" size={16} onClick={() => devices.choose(null)} />
    </>
  )
}
