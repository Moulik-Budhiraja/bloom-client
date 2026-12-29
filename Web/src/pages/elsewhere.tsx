// What's playing on another device, with everything it can be told from here.
import { useEffect, useRef, useState } from 'preact/hooks'
import { episodeCode, isVideo, subtitle, title, trackTitle } from '../api/item'
import type { Item } from '../api/types'
import { client } from '../state/accounts'
import { devices, open } from '../state/app'
import { useIsActive, usePageTitle } from '../state/pages'
import type { RemotePlayer } from '../state/remote'
import { back } from '../state/router'
import { playback } from '../player/playback'
import { artOf, hashOf as blurOf, pixels, RATIOS, shapeOf } from '../ui/art'
import { reachingPlay } from '../ui/card'
import { metrics } from '../ui/metrics'
import { Cover } from '../ui/picture'
import { Choices, FadingLine, IconButton, SolidButton, TextOption } from '../ui/pieces'
import { RemoteKeys, RemoteScrubber } from '../ui/playing-bar'
import { VolumeControl } from '../ui/scrubber'
import { Behind } from './playing'

type Side = 'Subtitles' | 'Audio'
const streams = (player: RemotePlayer, type: string) => (player.item?.MediaStreams ?? []).filter((one) => one.Type === type && one.Index != null)
const sidesOf = (player: RemotePlayer): Side[] => (!player.item || !isVideo(player.item) ? [] : [
  ...(player.takes('SetSubtitleStreamIndex') && streams(player, 'Subtitle').length ? ['Subtitles' as const] : []),
  ...(player.takes('SetAudioStreamIndex') && streams(player, 'Audio').length > 1 ? ['Audio' as const] : []),
])
const choicesOf = (player: RemotePlayer, side: Side): (readonly [number, string])[] => (side === 'Audio' ? streams(player, 'Audio').map((one) => [one.Index!, trackTitle(one)] as const) : [[-1, 'Off'], ...streams(player, 'Subtitle').map((one) => [one.Index!, trackTitle(one)] as const)])
const chosenOf = (player: RemotePlayer, side: Side) => (side === 'Audio' ? player.audio ?? -1 : player.subtitle)
const choose = (player: RemotePlayer, side: Side, index: number) => (side === 'Audio' ? devices.pickAudio : devices.pickSubtitle)(player, index)

export function ElsewherePage() {
  const all = metrics.value, last = useRef<RemotePlayer | null>(null), player = devices.shown.value ?? last.current, isActive = useIsActive()
  const [chosen, setSide] = useState<Side | null>(null), item = player?.item
  // While the page goes away it still shows what was on.
  last.current = player
  usePageTitle(player?.deviceName)
  useEffect(() => { devices.watch(isActive); if (isActive && item) playback.getReady(item, false); return () => devices.watch(false) }, [isActive, item?.Id])
  useEffect(() => setSide(null), [player?.id])
  const isUpright = all.isCompact, top = <header class="top"><div class="bar"><IconButton icon="back" label="Back" size={26} box={isUpright ? 44 : 40} class="leave" onClick={() => back()} /><DeviceNames player={player} /></div></header>
  if (!player || !item) return <div class="playing-page on-art">{top}</div>
  const sides = sidesOf(player), side = chosen && sides.includes(chosen) ? chosen : null, volume = player.takes('SetVolume') ? player.volume : undefined
  const loudness = volume != null && <VolumeControl volume={volume} isMuted={player.isMuted} size={24} onChange={(to) => devices.setVolume(player, to)} onMute={() => devices.toggleMute(player)} />
  const here = <SolidButton title="Play here" {...reachingPlay(item)} onClick={() => devices.playHere(player)} />
  return (
    <div class={`playing-page elsewhere on-art ${isUpright ? 'upright' : ''}`}>
      <Behind item={item} shape={shapeOf(item) === 'square' ? 'square' : 'poster'} />
      {top}
      {isUpright ? (
        <>
          <div class="playing-stage" key={side ?? ''}>{side ? <Tracks player={player} side={side} /> : <Art item={item} width={all.width - 2 * all.margin} height={Math.min(all.height * 0.42, Math.max(120, all.height - 440))} />}</div>
          <Name player={player} item={item} />
          {player.duration > 0 && <RemoteScrubber player={player} />}
          {player.canControl && <RemoteKeys player={player} isFull />}
          {loudness}
          <div class="elsewhere-line">{here}{sides.map((one) => <TextOption key={one} title={one} isOn={side === one} size={all.nav} onClick={() => setSide(side === one ? null : one)} />)}</div>
        </>
      ) : (
        <div class="playing-halves" style={{ gap: all.margin * 1.5 }}>
          <Art item={item} width={Math.min(560, all.width * 0.36)} height={all.height * 0.64} />
          <div class="elsewhere-side" style={{ width: Math.min(560, all.width * 0.42) }}>
            <Name player={player} item={item} />
            {player.duration > 0 && <RemoteScrubber player={player} />}
            {player.canControl && <div class="elsewhere-keys"><RemoteKeys player={player} isFull />{loudness}</div>}
            {sides.map((one) => <div class="elsewhere-tracks" key={one}><h2>{one}</h2><Choices label={one} options={choicesOf(player, one)} value={chosenOf(player, one)} onChange={(index) => choose(player, one, index)} /></div>)}
            {here}
          </div>
        </div>
      )}
    </div>
  )
}

/** The names of the devices that something is on, in place of a title. */
function DeviceNames({ player }: { player: RemotePlayer | null }) {
  const all = devices.playing.value, size = metrics.value.isCompact ? 24 : metrics.value.nav
  if (all.length < 2) return player && <h1 class="place-title deeper" style={{ fontSize: size }}>{player.deviceName}</h1>
  return <FadingLine class="device-names">{all.map((one) => <TextOption key={one.id} title={one.deviceName} isOn={one === player} size={size} dim={0.42} onClick={() => devices.pick(one)} />)}</FadingLine>
}

function Art({ item, width, height }: { item: Item; width: number; height: number }) {
  const owner = client.value, shape = shapeOf(item), size = Math.min(width, height * RATIOS[shape])
  return <span class="picture" style={{ width: size, height: size / RATIOS[shape] }}><Cover item={item} art={owner && artOf(item, shape, owner, pixels(size))} hash={blurOf(item, shape)} isEager /></span>
}

function Name({ player, item }: { player: RemotePlayer; item: Item }) {
  const isEpisode = item.Type === 'Episode' && !!item.SeriesName, second = isEpisode ? [episodeCode(item), title(item)].filter(Boolean).join(' · ') : subtitle(item)
  return (
    <div class="playing-name">
      <div><button type="button" onClick={() => open(item)}><h1>{isEpisode ? item.SeriesName : title(item)}</h1>{second && <span>{second}</span>}</button></div>
      {player.canControl && <IconButton icon="stop" label="Stop" size={26} onClick={() => devices.stop(player)} />}
    </div>
  )
}

/** On a phone the picture gives way to them. */
function Tracks({ player, side }: { player: RemotePlayer; side: Side }) {
  const now = chosenOf(player, side)
  return (
    <div class="playing-scroll elsewhere-list" role="radiogroup" aria-label={side}>
      {choicesOf(player, side).map(([index, name]) => <button type="button" key={index} role="radio" aria-checked={index === now} class={`playing-chapter ${index === now ? 'now' : 'faint'}`} onClick={() => choose(player, side, index)}><b>{name}</b></button>)}
    </div>
  )
}
