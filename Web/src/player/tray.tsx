// The player's menus: lines of text on the shade above the timeline.
import { useEffect, useLayoutEffect, useRef, useState } from 'preact/hooks'
import type { ComponentChildren } from 'preact'
import { clock } from '../api/format'
import { audioOf, channelLabel, isChannel, languageName, resumePosition, subtitle, subtitlesOf, title, trackTitle, versionNames } from '../api/item'
import { TICKS, type Item, type RemoteSubtitle } from '../api/types'
import { canHover } from '../state/device'
import { client } from '../state/accounts'
import { progressOf, user } from '../state/app'
import { SUBTITLE_HEIGHTS, SUBTITLE_SIZES } from '../state/preferences'
import { oneTileEach } from '../pages/title'
import { hashOf, pixels, poster, wide } from '../ui/art'
import { ProgressLine } from '../ui/card'
import { plain } from '../ui/long-text'
import { metrics } from '../ui/metrics'
import { Icon } from '../ui/icons'
import { Picture, useArt } from '../ui/picture'
import { FadingLine, LabelledRow, Lines, PercentStepper, Spinner, StepperLine, TextOption } from '../ui/pieces'
import { canDraw } from './profile'
import { CaptionLine, openSubtitleFile } from './captions'
import { FITS, controls, openedFile, showsFile, type Tray } from './controls'
import { SleepOptions, SpeedOptions } from './options'
import { canDelayAudio, engine, playback, type Repeat } from './playback'
import { previews } from './previews'
import { drawStill } from './timeline'

const Line = ({ title: name, children }: { title: string; children: ComponentChildren }) => <LabelledRow title={name}><FadingLine role="radiogroup" label={name}>{children}</FadingLine></LabelledRow>
const Turn = ({ title: name, to, isBack = false }: { title: string; to: Tray; isBack?: boolean }) => <button type="button" class="turn-to" onClick={() => controls.open(to)}>{isBack && <Icon name="back" size={17} />}{name}{!isBack && <Icon name="forward" size={17} />}</button>

export function TrayView({ tray }: { tray: Tray }) {
  switch (tray) {
    case 'tracks': return <Tracks />
    case 'timing': return <Timing />
    case 'look': return <Look />
    case 'find': return <FindSubtitles />
    case 'more': return <More />
    case 'browse': return <Browse />
  }
}

// MARK: Audio and subtitles

function Tracks() {
  const source = playback.source.value ?? undefined, sounds = audioOf(source), texts = subtitlesOf(source), now = playback.subtitleIndex.value, second = playback.secondSubtitleIndex.value, own = openedFile.value, policy = user.value?.Policy, others = texts.filter((one) => one.Index !== now && source && canDraw(one, source))
  const file = useRef<HTMLInputElement>(null)
  return (
    <div class="tray-text wide">
      <Lines>
        {sounds.length > 0 && <Line title="Audio">{sounds.map((one) => <TextOption key={one.Index} title={[trackTitle(one), sounds.length > 1 ? channelLabel(one.Channels) : null].filter(Boolean).join(', ')} isOn={playback.audioIndex.value === one.Index} role="radio" onClick={() => playback.selectAudio(one.Index)} />)}</Line>}
        <Line title="Subtitles">
          <TextOption title="Off" isOn={now == null && !showsFile.value} role="radio" onClick={() => { showsFile.value = false; playback.selectSubtitle(null) }} />
          {own && <TextOption title={own.name} isOn={showsFile.value} role="radio" onClick={() => { showsFile.value = true }} />}
          {texts.map((one) => <TextOption key={one.Index} title={trackTitle(one)} isOn={now === one.Index} role="radio" onClick={() => playback.selectSubtitle(one.Index)} />)}
        </Line>
        {(now != null || showsFile.value) && others.length > 0 && (
          <Line title="Second subtitles">
            <TextOption title="Off" isOn={second == null} role="radio" onClick={() => { playback.secondSubtitleIndex.value = null }} />
            {others.map((one) => <TextOption key={one.Index} title={trackTitle(one)} isOn={second === one.Index} role="radio" onClick={() => { playback.secondSubtitleIndex.value = one.Index }} />)}
          </Line>
        )}
      </Lines>
      <div class="turns">
        <Turn title="Look" to="look" />
        <Turn title="Timing" to="timing" />
        {navigator.onLine !== false && (policy?.EnableSubtitleManagement || policy?.IsAdministrator) && !playback.isLive.value && <Turn title="Find subtitles" to="find" />}
        <button type="button" class="turn-to" onClick={() => file.current?.click()}>Open a subtitle file</button>
        <input ref={file} type="file" multiple hidden accept=".srt,.ass,.ssa,.vtt,.sup,.sub,.idx" onChange={(event) => {
          const files = Array.from(event.currentTarget.files ?? [])
          event.currentTarget.value = ''
          const chosen = files.find((one) => !/\.idx$/i.test(one.name)) ?? files[0]
          if (!chosen) return
          const index = /\.sub$/i.test(chosen.name) ? files.find((one) => one.name.toLowerCase() === chosen.name.toLowerCase().replace(/\.sub$/, '.idx')) : undefined
          openSubtitleFile(chosen, index)
          controls.close()
        }} />
      </div>
    </div>
  )
}

const shift = (value: number, digits: number) => (value === 0 ? '0 s' : `${value > 0 ? '+' : '−'}${Math.abs(value).toFixed(digits)} s`)
function Timing() {
  const audio = playback.audioDelay.value, text = playback.subtitleDelay.value
  return (
    <div class="tray-text">
      <Lines>
        {canDelayAudio() && <Line title="Audio"><StepperLine name="Audio" text={shift(audio, 2)} less="earlier" more="later" canLess={audio > (engine.isFilm ? -5 : 0)} canMore={audio < 5} isUsual={audio === 0} onStep={(way) => playback.setAudioDelay(playback.audioDelay.peek() + way * 0.05)} onReset={() => playback.setAudioDelay(0)} /></Line>}
        <Line title="Subtitles"><StepperLine name="Subtitles" text={shift(text, 1)} less="earlier" more="later" isUsual={text === 0} onStep={(way) => playback.setSubtitleDelay(playback.subtitleDelay.peek() + way * 0.1)} onReset={() => playback.setSubtitleDelay(0)} /></Line>
      </Lines>
      <div class="turns"><Turn title="Tracks" to="tracks" isBack /></div>
    </div>
  )
}

/** How subtitles look, with a line of them to go by while nobody's talking. */
const Look = () => (
  <div class="tray-text">
    <div class="sample"><CaptionLine text="This is how they look" /></div>
    <Lines>
      <Line title="Size"><PercentStepper name="Size" setting="subtitleSize" range={SUBTITLE_SIZES} by={10} /></Line>
      <Line title="Height"><PercentStepper name="Height" setting="subtitlePosition" range={SUBTITLE_HEIGHTS} by={4} less="lower" more="higher" /></Line>
      <Line title="Background"><PercentStepper name="Background" setting="subtitleBackground" range={[0, 100]} by={10} less="lighter" more="darker" /></Line>
    </Lines>
    <div class="turns"><Turn title="Tracks" to="tracks" isBack /></div>
  </div>
)

const LANGUAGES = ['eng', 'spa', 'fre', 'ger', 'ita', 'por', 'dut', 'pol', 'swe', 'dan', 'nor', 'fin', 'tur', 'ara', 'hin', 'jpn', 'kor', 'chi', 'rus', 'ukr', 'gre', 'heb', 'vie', 'tha', 'ind']
/** Searches the server's subtitle providers. */
function FindSubtitles() {
  const [language, setLanguage] = useState(user.value?.Configuration?.SubtitleLanguagePreference || 'eng'), [results, setResults] = useState<RemoteSubtitle[] | null>(null), [failure, setFailure] = useState<string | null>(null), [busy, setBusy] = useState<string | null>(null)
  const id = playback.entry.value?.item.Id, isGone = useRef(false)
  useEffect(() => () => { isGone.current = true }, [])
  useEffect(() => {
    let isOver = false
    setResults(null)
    setFailure(null)
    if (id) client.value?.searchSubtitles(id, language).then((found) => { if (!isOver) setResults(found) }, () => { if (!isOver) setFailure("The server couldn't search for subtitles.") })
    return () => { isOver = true }
  }, [id, language])
  const add = async (one: RemoteSubtitle) => {
    if (!id || !one.Id || busy) return
    setBusy(one.Id)
    try {
      await client.value?.downloadSubtitle(one.Id, id)
      // The server scans the new file before it lists it.
      for (let i = 0; i < 8; i++) { await new Promise((resolve) => setTimeout(resolve, 1000)); if (playback.entry.peek()?.item.Id !== id || await playback.refreshStreams()) break }
      if (!isGone.current) controls.close()
    } catch { setFailure("The server couldn't download those subtitles.") }
    setBusy(null)
  }
  const list = LANGUAGES.includes(language) ? LANGUAGES : [language, ...LANGUAGES]
  return (
    <div class="tray-text find">
      <div class="languages"><FadingLine at={language} role="radiogroup" label="Language">{list.map((code) => <TextOption key={code} title={languageName(code) ?? code} isOn={code === language} role="radio" onClick={() => setLanguage(code)} />)}</FadingLine></div>
      <div class="found">
        {failure ? <p>{failure}</p> : !results ? <Spinner size={24} /> : !results.length ? <p>No subtitles found.</p> : results.map((one) => (
          <button type="button" key={one.Id} onClick={() => add(one)}>
            <b>{one.Name ?? 'Subtitles'}</b>
            {one.IsHashMatch && <span>Exact match</span>}
            <span class="last">{busy === one.Id ? <Spinner size={18} /> : one.DownloadCount != null ? `${one.DownloadCount.toLocaleString('en')} downloads` : one.ProviderName}</span>
          </button>
        ))}
      </div>
      <div class="turns"><Turn title="Tracks" to="tracks" isBack /></div>
    </div>
  )
}

// MARK: Everything else

export const QUALITIES: [string, number | null][] = [['Original', null], ['40 Mbps', 40_000_000], ['20 Mbps', 20_000_000], ['10 Mbps', 10_000_000], ['6 Mbps', 6_000_000], ['3 Mbps', 3_000_000], ['1.5 Mbps', 1_500_000], ['720 kbps', 720_000]]

function More() {
  const isLive = playback.isLive.value, sources = playback.item.value?.MediaSources ?? [], names = versionNames(sources), repeats: [Repeat, string][] = [['RepeatNone', 'Off'], ['RepeatOne', 'This'], ...(playback.queue.value.length > 1 ? [['RepeatAll', 'Everything'] as [Repeat, string]] : [])]
  return (
    <div class="tray-text">
      <Lines>
        {playback.canChangeSpeed.value && <Line title="Speed"><SpeedOptions /></Line>}
        {navigator.onLine !== false && <Line title="Quality">{QUALITIES.map(([name, bits]) => <TextOption key={name} title={name} isOn={playback.bitrateLimit.value === bits} role="radio" onClick={() => playback.setBitrate(bits)} />)}</Line>}
        {navigator.onLine !== false && sources.length > 1 && <Line title="Version">{sources.map((one, i) => <TextOption key={one.Id} title={names[i]} isOn={playback.source.value?.Id === one.Id} role="radio" onClick={() => { if (playback.source.value?.Id !== one.Id) playback.reload(one.Id) }} />)}</Line>}
        <Line title="Picture">{FITS.map(([fit, name]) => <TextOption key={fit} title={name} isOn={playback.fit.value === fit} role="radio" onClick={() => { playback.fit.value = fit }} />)}</Line>
        <Line title="Sleep timer"><SleepOptions /></Line>
        {!isLive && <Line title="Repeat">{repeats.map(([mode, name]) => <TextOption key={mode} title={name} isOn={playback.repeat.value === mode} role="radio" onClick={() => playback.setRepeat(mode)} />)}</Line>}
        <Line title="Playback info">
          <TextOption title="Off" isOn={!controls.showsStats.value} role="radio" onClick={() => { controls.showsStats.value = false }} />
          <TextOption title="On" isOn={controls.showsStats.value} role="radio" onClick={() => { controls.showsStats.value = true }} />
        </Line>
        {!canHover && <Line title="Touch"><TextOption title="On" isOn role="radio" onClick={() => {}} /><TextOption title="Locked" role="radio" onClick={controls.lock} /></Line>}
      </Lines>
    </div>
  )
}

/** Episodes, chapters, the queue and what this is about, as pictures along the timeline. */
function Browse() {
  type Tab = 'Episodes' | 'Channels' | 'Queue' | 'Chapters' | 'About'
  const { queue, chapters, entry, item } = playback, { heading, width, height } = metrics.value, chapterAt = chapters.value.findLastIndex((one) => (one.StartPositionTicks ?? 0) / TICKS <= playback.position.value)
  const tabs: Tab[] = [...(queue.value.length > 1 ? [playback.isLive.value ? 'Channels' : entry.value?.item.Type === 'Episode' ? 'Episodes' : 'Queue'] as Tab[] : []), ...(chapters.value.length > 1 ? ['Chapters'] as Tab[] : []), 'About']
  const [chosen, setChosen] = useState<Tab | null>(null), tab = chosen && tabs.includes(chosen) ? chosen : tabs[0], card = height < 500 ? 168 : Math.min(300, Math.max(200, width * 0.17)), current = entry.value?.key
  const about = playback.program.value ?? item.value, cast = oneTileEach(about?.People ?? []).slice(0, 8).map((one) => one.Name).join(', ')
  const list = queue.value.filter((one) => !one.isIntro), hasPictures = !!previews.value || chapters.value.some((one) => one.ImageTag)
  return (
    <div class="browse">
      <div class="tabs-line" role="tablist">{tabs.map((one) => <TextOption key={one} title={one} isOn={one === tab} size={heading * 0.92} role="tab" onClick={() => setChosen(one)} />)}</div>
      {(tab === 'Episodes' || tab === 'Queue') && (
        <Strip key={tab} width={card} count={list.length} current={list.findIndex((one) => one.key === current)} card={(i) => {
          const { key, item: one } = list[i], isEpisode = one.Type === 'Episode'
          return <TrayCard key={key} item={one} width={card} title={`${isEpisode && one.IndexNumber != null ? `${one.IndexNumber}. ` : ''}${title(one)}`} subtitle={isEpisode ? `Season ${one.ParentIndexNumber ?? 1}` : subtitle(one)} isCurrent={key === current} progress={resumePosition(one) > 0 || progressOf(one) != null ? progressOf(one) : null} onClick={() => playback.jump(key)} />
        }} />
      )}
      {tab === 'Channels' && (
        <Strip key={tab} width={card * 0.8} count={queue.value.length} current={playback.index.value} card={(i) => {
          const { key, item: one } = queue.value[i], isCurrent = key === current
          return <TrayCard key={key} item={one} width={card * 0.8} title={title(one)} subtitle={(isCurrent ? playback.program.value : one.CurrentProgram)?.Name ?? ''} isCurrent={isCurrent} onClick={() => playback.jump(key)} />
        }} />
      )}
      {tab === 'Chapters' && (
        <Strip key={`${tab}${hasPictures}`} width={hasPictures ? card : card * 0.62} count={chapters.value.length} current={chapterAt} card={(i) => {
          const one = chapters.value[i], start = (one.StartPositionTicks ?? 0) / TICKS
          return <TrayCard key={i} width={hasPictures ? card : card * 0.62} hasPicture={hasPictures} url={one.ImageTag && item.value ? client.value?.mediaUrl(`/Items/${item.value.Id}/Images/Chapter/${i}`, { tag: one.ImageTag, maxWidth: 600, quality: 90 }) : undefined} time={start} title={one.Name ?? `Chapter ${i + 1}`} subtitle={clock(start)} isCurrent={i === chapterAt} onClick={() => { playback.seek(start); controls.wake() }} />
        }} />
      )}
      {tab === 'About' && <div class="about"><p>{plain(about?.Overview ?? '') || "There's no description for this."}</p>{cast && <p class="cast">{cast}</p>}</div>}
    </div>
  )
}

/** A row of cards that starts at the one that's on. Only those that are near are made. */
function Strip({ width, count, current, card }: { width: number; count: number; current: number; card: (index: number) => ComponentChildren }) {
  const line = useRef<HTMLDivElement>(null), { gap, margin, width: whole } = metrics.value, step = width + gap, [offset, setOffset] = useState(0)
  useLayoutEffect(() => {
    // It stays at the start while the current one is in view there.
    if (current >= 0 && (current + 1) * step > whole - 2 * margin) { line.current!.scrollLeft = current * step; setOffset(line.current!.scrollLeft) }
  }, [])
  const from = Math.max(0, Math.floor((offset - whole) / step)), to = Math.min(count, Math.ceil((offset + 2 * whole) / step))
  return (
    <div class="strip" ref={line} onScroll={(event) => setOffset(event.currentTarget.scrollLeft)}>
      <div style={{ width: count * step - gap + 2 * margin, paddingLeft: margin + from * step, gap }}>{Array.from({ length: Math.max(0, to - from) }, (_, i) => card(from + i))}</div>
    </div>
  )
}

interface TrayCardProps { item?: Item; url?: string; /** Chapters without a picture use the one that the timeline shows at their start. */ time?: number; hasPicture?: boolean; width: number; title: string; subtitle: string; isCurrent: boolean; progress?: number | null; onClick: () => void }
function TrayCard({ item, url: given, time, hasPicture = true, width, title: name, subtitle: line, isCurrent, progress, onClick }: TrayCardProps) {
  const owner = client.value, isLogo = !!item && isChannel(item), { url: found } = useArt(item && owner ? (isLogo ? poster : wide)(item, owner, pixels(width)) : null), url = given ?? found
  const warm = item && !isCurrent && !isLogo ? {
    onPointerEnter: (event: PointerEvent) => { if (event.pointerType === 'mouse') playback.getReady(item, !playback.isSmall.peek(), true) },
    onPointerDown: () => playback.getReady(item, !playback.isSmall.peek(), true),
  } : {}
  return (
    <button type="button" class={`tray-card ${isCurrent ? 'current' : ''}`} style={{ width }} aria-current={isCurrent || undefined} {...warm} onClick={onClick}>
      {hasPicture && (
        <span class={`frame ${isLogo ? 'logo' : ''}`} style={{ height: width * 9 / 16 }}>
          {!url && isLogo && <em>{item!.ChannelNumber ?? item!.Number ?? name}</em>}
          {url ? <Picture url={url} hash={item && !isLogo ? hashOf(item, 'wide') : undefined} fit={isLogo ? 'contain' : 'cover'} /> : time != null && <StillAt time={time + 1} />}
          {progress != null && !isCurrent && <ProgressLine value={progress} />}
        </span>
      )}
      <b>{name}</b><span class="line">{line}</span>
    </button>
  )
}
function StillAt({ time }: { time: number }) {
  const canvas = useRef<HTMLCanvasElement>(null), source = previews.value
  useEffect(() => { let isOver = false; source?.at(time).then((still) => { if (!isOver) drawStill(canvas.current, still) }); return () => { isOver = true } }, [source, time])
  return <canvas ref={canvas} class="layer" />
}
