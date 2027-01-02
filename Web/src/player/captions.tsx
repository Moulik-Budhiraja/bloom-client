// Subtitles over the picture. Plain text is written by the page, and the rest is drawn by parts that are only fetched when a film has such subtitles.
import { effect } from '@preact/signals'
import { useEffect, useLayoutEffect, useRef, useState } from 'preact/hooks'
import { isVideo, subtitlesOf, videoOf } from '../api/item'
import { client } from '../state/accounts'
import { show } from '../state/app'
import { settings } from '../state/preferences'
import { metrics } from '../ui/metrics'
import { controls, openedFile, showsFile } from './controls'
import { at, fromBlock, fromFile, fromServer, fromStyled, fromSub, type Cue, type TrackEvents } from './cues'
import { EmbeddedSubtitles, isMatroska } from './mkv'
import { engine, localMedia, playback, trackKey } from './playback'
import { isDvdSubtitle, isPictureSubtitle, isStyledSubtitle, isTextSubtitle } from './profile'
import type { Embedded, Rect, Renderer, RendererOptions } from './renderer'
import { subtitleStyle } from './subtitle-style'

interface Track { key: string; codec: string; url: string; /** The video's own file, and which of its tracks this is, for subtitles that can be read right out of it. */ file?: { url: string; place: number }; /** Whether getting it out of a file this large would take the server too long. */ isSlow?: boolean; /** For what the server has as lines of text. */ lines?: string; fonts?: { url: string; name: string }[]; isOwn?: boolean }

let opening = 0
/** A file from this computer, which only this tab knows. */
export async function openSubtitleFile(file: File, index?: File) {
  const mine = ++opening
  let codec = file.name.split('.').at(-1)!.toLowerCase(), embedded: Embedded | undefined
  if (codec === 'sub') {
    try {
      const bytes = new Uint8Array(await file.slice(0, 3).arrayBuffer())
      if (bytes[0] === 0 && bytes[1] === 0 && bytes[2] === 1) {
        const { vobSub } = await import('./dvd')
        embedded = vobSub(new Uint8Array(await file.arrayBuffer()), index ? new Uint8Array(await index.arrayBuffer()) : null)
        codec = 'vobsub'
      }
    } catch { if (mine === opening) show("That file can't be opened."); return }
    if (mine !== opening) return
  } else if (!isTextSubtitle(codec) && codec !== 'sup') return show("That file can't be opened.")
  playback.selectSubtitle(null)
  dropFile()
  openedFile.value = { name: file.name, codec: codec === 'sup' ? 'pgssub' : codec, url: URL.createObjectURL(file), embedded }
  showsFile.value = true
}
export function dropFile() { opening++; if (openedFile.peek()) URL.revokeObjectURL(openedFile.peek()!.url); openedFile.value = null; showsFile.value = false }
if (typeof document !== 'undefined') {
  let last: string | undefined
  // It belongs to the video it was opened for, and to nothing that's chosen after it.
  effect(() => { const now = `${client.value?.accountKey}/${playback.item.value?.Id}`; if (now !== last) { last = now; dropFile() } })
  effect(() => { if (playback.subtitleIndex.value != null) dropFile() })
}

function trackOf(at: number | null): Track | null {
  const owner = client.value, item = playback.item.value, source = playback.source.value, stream = at == null ? undefined : subtitlesOf(source ?? undefined).find((one) => one.Index === at)
  if (!owner || !item || !source || !stream || !isVideo(item)) return null
  const start = `/Videos/${item.Id}/${source.Id}/Subtitles/${stream.Index}/0/Stream`, codec = (stream.Codec ?? '').toLowerCase()
  const saved = localMedia.value?.subtitles[stream.Index]
  if (saved) return { key: saved, url: saved, codec, isOwn: true }
  const fonts = (source.MediaAttachments ?? []).filter((one) => /ttf|otf|ttc|font|opentype|truetype/i.test(`${one.Codec} ${one.MimeType} ${one.FileName?.split('.').at(-1)}`))
  const place = (source.MediaStreams ?? []).filter((one) => !one.IsExternal).findIndex((one) => one.Index === stream.Index), isInside = !stream.IsExternal && place >= 0
  return {
    file: isInside && isMatroska(source) ? { url: localMedia.value?.file ?? owner.mediaUrl(`/Videos/${item.Id}/stream.mkv`, { static: true, mediaSourceId: source.Id, tag: source.ETag }), place } : undefined, isSlow: isInside && (source.Size ?? 0) > 4e9,
    key: (localMedia.value?.file ?? '') + '/' + trackKey(source, stream), codec, lines: `${start}.js`,
    url: owner.mediaUrl(`${start}.${isPictureSubtitle(codec) ? 'sup' : codec === 'ssa' ? 'ssa' : 'ass'}`),
    fonts: fonts.map((one) => ({ url: owner.mediaUrl(`/Videos/${item.Id}/${source.Id}/Attachments/${one.Index}`), name: one.FileName ?? '' })),
  }
}

// MARK: Text

const read = new Map<string, Promise<Cue[]>>()
/** The server may have to read a whole film to get at its subtitles, so it gets all the time it needs, and nobody asks twice. */
function cuesOf(track: Track): Promise<Cue[]> {
  const known = read.get(track.key)
  if (known) return known
  const picture = videoOf(playback.source.peek() ?? undefined)
  const task = track.isOwn
    ? fetch(track.url).then((answer) => answer.text()).then((text) => {
      if (track.codec !== 'sub') return isStyledSubtitle(track.codec) ? fromStyled(text) : fromFile(text)
      const cues = fromSub(text, picture?.RealFrameRate || picture?.AverageFrameRate)
      if (!cues.length) throw Error('No subtitles')
      return cues
    })
    : client.value!.send('GET', track.lines!, {}, undefined, undefined, 900).then((answer) => answer.json() as Promise<TrackEvents>).then(fromServer)
  read.set(track.key, task)
  task.catch(() => read.delete(track.key))
  if (read.size > 8) read.delete(read.keys().next().value!)
  return task
}

/** Where the picture is on the screen, without the bars beside or over it. */
export function pictureBox(): Rect {
  const { width, height } = metrics.value, wide = engine.video.videoWidth || 16, high = engine.video.videoHeight || 9, fit = playback.fit.value
  if (fit === 'stretch') return { x: 0, y: 0, width, height }
  const scale = fit === 'fill' ? Math.max(width / wide, height / high) : Math.min(width / wide, height / high)
  return { x: (width - wide * scale) / 2, y: (height - high * scale) / 2, width: wide * scale, height: high * scale }
}

/** Opens the track inside the video's own file, and keeps fetching what's about to be shown. `null` says that it can't be read there. */
function useEmbedded(track: Track): EmbeddedSubtitles | null | undefined {
  const [found, setFound] = useState<EmbeddedSubtitles | null | undefined>(track.file ? undefined : null)
  useEffect(() => {
    if (!track.file) return
    let isOver = false
    const made = new EmbeddedSubtitles(track.file.url, track.file.place), look = () => made.near(playback.now() - playback.subtitleDelay.peek())
    made.open().then((kind) => { if (isOver) return; if (kind) look(); setFound(kind ? made : null) }, () => { if (!isOver) setFound(null) })
    const timer = setInterval(look, 1000), stop = followVideo(look)
    return () => { isOver = true; clearInterval(timer); stop(); made.close() }
  }, [track.key])
  return found
}

const EVENTS = ['seeked', 'seeking', 'playing', 'pause', 'ratechange', 'loadeddata'] as const
/** Runs whenever time has jumped, stopped or gone on. */
function followVideo(run: () => void) { for (const name of EVENTS) engine.video.addEventListener(name, run); return () => { for (const name of EVENTS) engine.video.removeEventListener(name, run) } }

/** The lines that belong to this moment. It looks again right when that changes. */
function useLines(cues: Cue[]): Cue[] {
  const [shown, setShown] = useState<Cue[]>([]), delay = playback.subtitleDelay.value
  useEffect(() => {
    let timer = 0, last: Cue[] | null = null
    const look = () => {
      clearTimeout(timer)
      const time = playback.now() - delay, found = at(cues, time)
      if (!last || found.shown.length !== last.length || found.shown.some((one, i) => one !== last![i])) { last = found.shown; setShown(found.shown) }
      if (!engine.isPaused) timer = window.setTimeout(look, Math.min(1000, Math.max(8, (found.next - time) * 1000 / (engine.video.playbackRate || 1))))
    }
    const stop = followVideo(look)
    look()
    return () => { stop(); clearTimeout(timer) }
  }, [cues, delay])
  return shown
}

/** Only slanted text is kept, and everything else is shown as it's written. */
const Words = ({ text }: { text: string }) => <>{text.split(/(<i>[\s\S]*?<\/i>)/gi).map((part, i) => { const slanted = /^<i>([\s\S]*)<\/i>$/i.exec(part), plain = (slanted ? slanted[1] : part).replace(/<\/?i>/gi, ''); return slanted ? <i key={i}>{plain}</i> : plain })}</>

/** A line that shows how subtitles look, as the player draws them. */
export const CaptionLine = ({ text, isSecond }: { text: string; isSecond?: boolean }) => {
  const { height, width } = metrics.value, { bottom: _, ...style } = subtitleStyle(settings.value, height, { width, isSecond })
  return <p class="caption" style={style}><Words text={text} /></p>
}

function TextCaptions({ track, isSecond }: { track: Track; isSecond?: boolean }) {
  const [cues, setCues] = useState<Cue[]>([]), embedded = useEmbedded(track)
  useEffect(() => {
    if (embedded === undefined) return
    let isOver = false
    if (embedded) {
      const kind = embedded.kind === 'ass' ? 'ass' : 'text', made = new WeakMap<object, Cue | null>()
      const take = () => setCues(embedded.blocks().flatMap((one) => { if (!made.has(one)) made.set(one, fromBlock(kind, one)); return made.get(one) ?? [] }))
      embedded.onChange = take
      take()
    } else cuesOf(track).then((found) => { if (!isOver) setCues(found) }, () => { if (!isOver) show("Those subtitles couldn't be read.") })
    return () => { isOver = true }
  }, [embedded])
  useNativeCaptions(cues, !!isSecond)
  const shown = useLines(cues), { width, height } = metrics.value
  if (!shown.length) return null
  const shape = (engine.video.videoHeight || 9) / (engine.video.videoWidth || 16), base = parseFloat(subtitleStyle(settings.value, height, { width, shape }).bottom)
  const isUp = controls.isVisible.value, groups = (['top', 'middle', 'bottom'] as const).map((place) => [place, shown.filter((one) => (isSecond ? 'top' : one.place) === place)] as const)
  return (
    <>
      {groups.map(([place, lines]) => lines.length > 0 && (
        <div key={place} class={`captions at-${place}`} style={place === 'top' ? { paddingTop: isUp ? 90 : height * 0.055 } : place === 'bottom' ? { paddingBottom: Math.max(base, lift()) } : undefined}>
          {lines.map((one) => <CaptionLine key={`${one.start}/${one.text}`} text={one.text} isSecond={isSecond} />)}
        </div>
      ))}
    </>
  )
}
/** Subtitles rise to stay clear of the controls. */
export const lift = () => (controls.isVisible.value ? Math.max(isTouchPlayer() ? 96 : 150, controls.tray.value ? controls.trayHeight.value + 24 : 0) : 0)
const isTouchPlayer = () => document.documentElement.classList.contains('touch')

type OwnPlayer = HTMLVideoElement & { webkitDisplayingFullscreen?: boolean }
const isInOwnPlayer = () => !!(engine.video as OwnPlayer).webkitDisplayingFullscreen || playback.isSmall.peek()
/** Whether an iPhone's own player or the small window has the picture now. */
function useOwnPlayer() {
  const [isOn, setOn] = useState(isInOwnPlayer)
  useEffect(() => {
    const look = () => setOn(isInOwnPlayer()), names = ['webkitbeginfullscreen', 'webkitendfullscreen'], stop = playback.isSmall.subscribe(look)
    for (const name of names) engine.video.addEventListener(name, look)
    return () => { stop(); for (const name of names) engine.video.removeEventListener(name, look) }
  }, [])
  return isOn
}

/** An iPhone's own player and the small window know nothing of this page, so they get the lines in their own way. */
function useNativeCaptions(cues: Cue[], second: boolean) {
  const isOn = useOwnPlayer(), delay = playback.subtitleDelay.value, label = second ? 'Bloom 2' : 'Bloom'
  useEffect(() => {
    const video = engine.video as OwnPlayer
    if (!cues.length || !('webkitDisplayingFullscreen' in video) || typeof VTTCue === 'undefined') return
    const list = [...video.textTracks].find((one) => one.label === label) ?? video.addTextTrack('subtitles', label)
    list.mode = isInOwnPlayer() ? 'showing' : 'hidden'
    for (const one of cues) {
      if (one.end + delay <= 0) continue
      const cue = new VTTCue(Math.max(0, one.start + delay), one.end + delay, one.text)
      if (second || one.place === 'top') cue.line = 1
      list.addCue(cue)
    }
    return () => { for (const one of [...list.cues ?? []]) list.removeCue(one); list.mode = 'disabled' }
  }, [cues, delay, label])
  useEffect(() => {
    const list = [...engine.video.textTracks].find((one) => one.label === label)
    if (list && cues.length) list.mode = isOn ? 'showing' : 'hidden'
  }, [isOn, cues, label])
}

// MARK: Drawn

const openers: Record<'ass' | 'pgs', () => Promise<(options: RendererOptions) => Promise<Renderer>>> = {
  ass: () => import('./ass').then((one) => one.openAss),
  pgs: () => import('./pgs').then((one) => one.openPgs),
}

function DrawnCaptions({ track, kind, embedded, isSecond, onReady, onFailure }: { track: Track; isSecond?: boolean; kind: 'ass' | 'pgs'; embedded?: Embedded; onReady?: () => void; onFailure: () => void }) {
  const drawing = useRef<Renderer | null>(null)
  useLayoutEffect(() => {
    let isOver = false
    // They're part of the picture, so they lie right on it and under the shade of the controls.
    const host = Object.assign(document.createElement('div'), { className: 'drawn' })
    document.querySelector('.player .stage')!.append(host)
    const fail = (error: unknown) => { if (isOver) return; console.warn('Bloom: subtitles failed', error); onFailure() }
    openers[kind]().then((open) => (isOver ? null : open({
      url: track.url, embedded, isSecond, host, fonts: track.fonts, box: pictureBox, frame: () => ({ width: engine.video.videoWidth || 1920, height: engine.video.videoHeight || 1080 }),
      time: () => playback.now() - playback.subtitleDelay.peek(), isMoving: () => !engine.isPaused && !engine.isWaiting, onFailure: fail,
    }))).then((made) => { if (isOver) made?.destroy(); else { drawing.current = made; onReady?.() } }, fail)
    const stop = followVideo(() => drawing.current?.refresh())
    return () => { isOver = true; stop(); drawing.current?.destroy(); drawing.current = null; host.remove() }
  }, [track.key, kind, isSecond])
  const { width, height } = metrics.value
  useEffect(() => { drawing.current?.refresh() }, [width, height, playback.fit.value, playback.subtitleDelay.value])
  return null
}

/** The words alone are read out of the video's file in a moment, and stand in until the server has the whole file with its looks. They're also all that an iPhone's own player can show. */
function StyledCaptions({ track, onFailure }: { track: Track; onFailure: () => void }) {
  const [isReady, setReady] = useState(false), isElsewhere = useOwnPlayer()
  return <><DrawnCaptions track={track} kind="ass" onReady={() => setReady(true)} onFailure={onFailure} />{((!isReady && track.file) || isElsewhere) && <TextCaptions track={track} />}</>
}

function PictureCaptions({ track, isSecond }: { track: Track; isSecond?: boolean }) {
  const embedded = useEmbedded(track), isTooSlow = embedded === null && (track.isSlow || isDvdSubtitle(track.codec))
  const fail = () => {
    if (isSecond) playback.secondSubtitleIndex.value = null
    if (isSecond || track.isOwn) show("Those subtitles couldn't be read.")
    else playback.burnSubtitle()
  }
  useEffect(() => { if (isTooSlow) fail() }, [isTooSlow])
  return embedded === undefined || isTooSlow ? null : <DrawnCaptions track={track} kind="pgs" isSecond={isSecond} embedded={embedded ?? undefined} onFailure={fail} />
}

function Captions({ track, isSecond }: { track: Track; isSecond?: boolean }) {
  const [asText, setAsText] = useState(false)
  // Two styled tracks would lie over each other.
  if (!asText && !isSecond && isStyledSubtitle(track.codec) && !settings.value.subtitleOverrideStyled) return <StyledCaptions track={track} onFailure={() => setAsText(true)} />
  return isPictureSubtitle(track.codec) || isDvdSubtitle(track.codec) ? <PictureCaptions track={track} isSecond={isSecond} /> : <TextCaptions track={track} isSecond={isSecond} />
}

export function CaptionLayer() {
  const own = showsFile.value && openedFile.value, first: Track | null = own ? { key: own.url, codec: own.codec, url: own.url, isOwn: true } : playback.isBurnt() ? null : trackOf(playback.subtitleIndex.value), second = trackOf(playback.secondSubtitleIndex.value)
  const { height } = metrics.value
  // On a phone the options need the whole picture, and so does a place on the timeline that's being looked at.
  const isAway = controls.isPeeking.value || (height < 500 && lift() > height * 0.64)
  return (
    <div class={`caption-layer ${isAway ? 'away' : ''}`} aria-live="off">
      {first && (own && own.embedded
        ? <DrawnCaptions key={first.key} track={first} kind="pgs" embedded={own.embedded} onFailure={() => show("Those subtitles couldn't be read.")} />
        : <Captions key={first.key} track={first} />)}
      {second && (own || playback.subtitleIndex.value != null) && <Captions key={`second ${second.key}`} track={second} isSecond />}
    </div>
  )
}
