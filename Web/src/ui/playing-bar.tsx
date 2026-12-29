// What's playing, at the foot of every page, here or on another device.
import { useEffect, useRef, useState } from 'preact/hooks'
import { artistLine, isAudio, title } from '../api/item'
import type { Item } from '../api/types'
import { playback } from '../player/playback'
import '../player/now-playing'
import { client } from '../state/accounts'
import { devices, go, isCovered, isImmersive } from '../state/app'
import { settings } from '../state/preferences'
import type { RemotePlayer } from '../state/remote'
import { hashOf } from '../state/router'
import { pixels, poster, shapeOf, wide } from './art'
import { showsElsewhere, showsFooter } from './bar'
import { isCompact, metrics } from './metrics'
import { Cover, Picture, useArt } from './picture'
import { IconButton, usePresence } from './pieces'
import { Scrubber, VolumeControl } from './scrubber'

export function PlayingBar() {
  const isOn = showsFooter(), player = showsElsewhere() ? devices.bar.value : null, item = playback.item.value ?? playback.entry.value?.item, { isThere, isShown } = usePresence(isOn, 300)
  // While it goes away it still shows what was on.
  const last = useRef<{ player: RemotePlayer | null; item?: Item }>({ player: null })
  if (isOn) last.current = { player, item }
  if (!isThere) return null
  const now = last.current, state = `${isShown ? 'on' : ''} ${isImmersive.value ? 'low' : ''}`
  return (
    <>
      <div class={`playing-glass ${state}`} />
      <section class={`playing-bar ${state}`} aria-label={now.player ? 'Playing on another device' : 'Now playing'} inert={!isOn || isCovered.value}>
        {now.player ? <RemoteBar key="remote" player={now.player} /> : now.item && <MusicBar key="music" item={now.item} />}
      </section>
    </>
  )
}

export const isAudiobook = () => playback.entry.value?.item.Type === 'AudioBook'
export const togglePlay = () => (playback.isHalted.value ? playback.resume() : playback.pause())

/** Where the song is, which changes several times a second. */
export function SongScrubber() {
  const last = useRef({ position: 0, duration: 0 })
  if (playback.isActive.value) last.current = { position: playback.position.value, duration: playback.duration.value }
  return <Scrubber {...last.current} onSeek={playback.seek} />
}

function MusicBar({ item }: { item: Item }) {
  const compact = isCompact.value, owner = client.value, { skipBack, skipForward, volume, muted } = settings.value, isBook = isAudiobook(), halted = playback.isHalted.value
  return (
    <>
      <a class="playing-song" href={hashOf({ page: 'playing' })} title="Now playing" draggable={false} onClick={(event) => { if (event.metaKey || event.ctrlKey || event.shiftKey) return; event.preventDefault(); go({ page: 'playing' }) }}>
        <span class="playing-art"><Cover item={item} art={owner && poster(item, owner, pixels(52))} isEager /></span>
        <span class="playing-words"><b>{title(item)}</b><span>{artistLine(item)}</span></span>
      </a>
      <div class="playing-buttons">
        {isBook ? <IconButton icon="rewind" label={`Back ${skipBack} seconds`} size={26} seconds={skipBack} onClick={() => playback.skip(-skipBack)} /> : !compact && <IconButton icon="previous" label="Previous" size={26} onPointerDown={() => { if (playback.hasPrevious.value) playback.getReady(playback.queue.value[playback.index.value - 1].item, true, true) }} onClick={playback.previous} />}
        <IconButton icon={halted ? 'play' : 'pause'} label={halted ? 'Play' : 'Pause'} size={32} box={46} onClick={togglePlay} />
        {isBook ? <IconButton icon="ahead" label={`Forward ${skipForward} seconds`} size={26} seconds={skipForward} onClick={() => playback.skip(skipForward)} /> : <IconButton icon="next" label="Next" size={26} onPointerDown={() => { if (playback.nextEntry.value) playback.getReady(playback.nextEntry.value.item, true, true) }} onClick={playback.next} />}
      </div>
      {!compact && <SongScrubber />}
      {playback.canSetVolume && metrics.value.width > 1000 && <VolumeControl volume={volume} isMuted={muted} size={24} onChange={playback.setVolume} onMute={() => playback.setMuted(!muted)} />}
      <IconButton icon="close" label="Stop" size={22} class="playing-close" onClick={playback.stop} />
    </>
  )
}

/** Where it is on the other device, counting on between two answers of the server. */
export function RemoteScrubber({ player }: { player: RemotePlayer }) {
  const [, draw] = useState(0)
  useEffect(() => { const timer = setInterval(() => draw((n) => n + 1), 500); return () => clearInterval(timer) }, [])
  return <div class="remote-scrubber" inert={!player.canSeek}><Scrubber position={player.position()} duration={player.duration} onSeek={(time) => devices.seek(player, time)} /></div>
}

/** Back, play and forward for a film, and the song before and after for music. `isFull` is larger and has all of them. */
export function RemoteKeys({ player, isFull = false }: { player: RemotePlayer; isFull?: boolean }) {
  const { item } = player, { skipBack, skipForward } = settings.value, isSong = !!item && isAudio(item) && item.Type !== 'AudioBook', hasNext = isSong || (isFull && item?.Type === 'Episode')
  const size = isFull ? 36 : 26, box = isFull ? 54 : 40, skips = !isSong && player.canSeek
  return (
    <div class={`playing-buttons ${isFull ? 'full' : ''}`}>
      {hasNext && <IconButton icon="previous" label="Previous" size={size} box={box} onClick={() => devices.previous(player)} />}
      {skips && <IconButton icon="rewind" label={`Back ${skipBack} seconds`} size={size} box={box} seconds={skipBack} onClick={() => devices.skip(player, -skipBack)} />}
      <IconButton icon={player.isPaused ? 'play' : 'pause'} label={player.isPaused ? 'Play' : 'Pause'} size={isFull ? 50 : 32} box={isFull ? 66 : 46} onClick={() => devices.togglePlay(player)} />
      {skips && <IconButton icon="ahead" label={`Forward ${skipForward} seconds`} size={size} box={box} seconds={skipForward} onClick={() => devices.skip(player, skipForward)} />}
      {hasNext && <IconButton icon="next" label="Next" size={size} box={box} onClick={() => devices.next(player)} />}
    </div>
  )
}

function RemoteBar({ player }: { player: RemotePlayer }) {
  const compact = isCompact.value, owner = client.value, { item } = player, isSquare = !!item && shapeOf(item) === 'square', { url } = useArt(item && owner ? (isSquare ? poster : wide)(item, owner, 240) : null), hasLength = player.duration > 0
  const inside = (
    <>
      {url && <span class={isSquare ? 'playing-art' : 'playing-still'}><Picture url={url} isEager />{compact && !isSquare && hasLength && <i class="playing-progress"><b style={{ width: `${player.position() / player.duration * 100}%` }} /></i>}</span>}
      <span class="playing-words"><b>{item ? item.SeriesName ?? title(item) : 'Nothing playing'}</b><span>On {player.deviceName}</span></span>
    </>
  )
  const see = () => { devices.pick(player); go({ page: 'elsewhere' }) }
  return (
    <>
      {item ? <a class="playing-song remote" href={hashOf({ page: 'elsewhere' })} title={`Playing on ${player.deviceName}`} draggable={false} onClick={(event) => { if (event.metaKey || event.ctrlKey || event.shiftKey) return; event.preventDefault(); see() }}>{inside}</a> : <span class="playing-song remote">{inside}</span>}
      {item && player.canControl && (compact ? <IconButton icon={player.isPaused ? 'play' : 'pause'} label={player.isPaused ? 'Play' : 'Pause'} size={32} box={46} onClick={() => devices.togglePlay(player)} /> : <RemoteKeys player={player} />)}
      {!compact && (item && hasLength ? <RemoteScrubber player={player} /> : <span class="playing-gap" />)}
      {!compact && item && metrics.value.width > 1000 && player.takes('SetVolume') && player.volume != null && <VolumeControl volume={player.volume} isMuted={player.isMuted} size={24} onChange={(to) => devices.setVolume(player, to)} onMute={() => devices.toggleMute(player)} />}
      <IconButton icon="close" label={devices.target.value ? 'Disconnect' : 'Hide'} size={22} class="playing-close" onClick={devices.putAway} />
    </>
  )
}
