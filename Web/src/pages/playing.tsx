// The song, its words and what's coming.
import { computed } from '@preact/signals'
import type { ComponentChildren } from 'preact'
import { useEffect, useLayoutEffect, useMemo, useRef, useState } from 'preact/hooks'
import { clock } from '../api/format'
import { artistLine, isAudio, runtime, subtitle, title } from '../api/item'
import { TICKS, type Item, type LyricLine } from '../api/types'
import { playback, type QueueEntry, type SleepTimer } from '../player/playback'
import { client } from '../state/accounts'
import { isFavorite, setFavorite } from '../state/app'
import { returns, usePageTitle } from '../state/pages'
import { settings } from '../state/preferences'
import { back } from '../state/router'
import { hashOf as blurOf, pixels, poster, wide } from '../ui/art'
import { blurUrl } from '../ui/blurhash'
import { useItemMenu } from '../ui/card'
import { makeFrost } from '../ui/frost'
import { Icon } from '../ui/icons'
import { openAt } from '../ui/menu'
import { metrics } from '../ui/metrics'
import { Cover, useArt } from '../ui/picture'
import { Choices, IconButton, TextOption } from '../ui/pieces'
import { isAudiobook, SongScrubber, togglePlay } from '../ui/playing-bar'
import { SortableList } from '../ui/sortable'
import { ArtistLink } from './artist'

type Tab = 'Chapters' | 'Lyrics' | 'Queue' | 'Options'
const tabsNow = (): Tab[] => (!isAudiobook() ? ['Lyrics', 'Queue', 'Options'] : playback.chapters.value.length > 1 ? ['Chapters', 'Queue', 'Options'] : ['Queue', 'Options'])

export function PlayingPage() {
  const all = metrics.value, last = useRef<Item | undefined>(undefined), item = playback.item.value ?? playback.entry.value?.item ?? last.current, tabs = tabsNow()
  const [chosen, setTab] = useState<Tab>(() => (isAudiobook() && playback.chapters.peek().length > 1 ? 'Chapters' : playback.lyrics.peek() ? 'Lyrics' : 'Queue')), [showsSide, setShowsSide] = useState(false)
  // While the page goes away it still shows what was on.
  last.current = item
  usePageTitle(item && title(item))
  if (!item) return null
  const tab = tabs.includes(chosen) ? chosen : tabs[0], isUpright = all.isCompact
  // A window that's hardly taller than the controls has a smaller cover.
  const room = all.height - 82 - 136 - 2.75 * all.heading - 1.45 * all.body, art = isUpright ? Math.min(all.width - 2 * all.margin, all.height * 0.42) : Math.max(72, Math.min(all.width * 0.36, all.height * 0.52, room))
  const cover = <span class="picture" style={{ width: art, height: art }}><CoverNow item={item} size={art} /></span>
  return (
    <div class={`playing-page on-art ${isUpright ? 'upright' : ''}`}>
      <Behind item={item} />
      <header class="top"><div class="bar"><IconButton icon="back" label="Back" size={26} box={isUpright ? 44 : 40} class="leave" onClick={() => back()} /></div></header>
      {isUpright ? (
        <>
          <div class="playing-stage" key={showsSide ? tab : ''}>{showsSide ? <Side tab={tab} /> : cover}</div>
          <Controls item={item} />
          <div class="playing-tabs">{tabs.map((one) => <TextOption key={one} title={one} isOn={showsSide && tab === one} size={all.nav} onClick={() => { setShowsSide(!(showsSide && tab === one)); setTab(one) }} />)}</div>
        </>
      ) : (
        <div class="playing-halves" style={{ gap: all.margin * 1.5 }}>
          <div style={{ width: Math.max(art, 290) }}>{cover}<Controls item={item} /></div>
          <Side tab={tab} tabs={tabs} onTab={setTab} />
        </div>
      )}
    </div>
  )
}

/** The songs of one album share a cover, so it stays through a change of song. */
function CoverNow({ item, size }: { item: Item; size: number }) {
  const owner = client.value
  return <Cover item={item} art={owner && poster(item, owner, pixels(size))} hash={blurOf(item, 'square')} isEager />
}

const made = new Map<string, string>()
/** The cover out of focus, over the whole window. Another one fades in over the last. */
function Behind({ item }: { item: Item }) {
  const owner = client.value, { url } = useArt(owner && poster(item, owner, 600)), known = url ? made.get(url) : undefined, [shown, setShown] = useState<string[]>(known ? [known] : []), hash = blurUrl(blurOf(item, 'square'))
  useEffect(() => {
    let isOver = false, timer = 0
    const put = (frost: string | null) => {
      if (isOver) return
      setShown((old) => (old.at(-1) === frost ? old : [...old.slice(-1), ...(frost ? [frost] : [])]))
      timer = window.setTimeout(() => setShown(frost ? [frost] : []), 400)
    }
    if (!url) { put(null); return () => { isOver = true; clearTimeout(timer) } }
    if (made.has(url)) put(made.get(url)!)
    else {
      const image = new Image()
      image.src = url
      // While the cover itself is being shown for the first time, Safari says that the picture is ready before there's anything to draw. The second time it's true.
      image.decode().then(() => image.decode()).then(() => { const frost = makeFrost(image)?.url; if (frost) { made.set(url, frost); if (made.size > 40) made.delete(made.keys().next().value!) } put(frost ?? null) }, () => put(null))
    }
    return () => { isOver = true; clearTimeout(timer) }
  }, [url, returns.value])
  return <div class="playing-behind" aria-hidden>{!shown.length && url && hash && <img class="layer" src={hash} alt="" style={{ filter: 'brightness(.42)' }} />}{shown.map((one) => <img class="layer appears" key={one} src={one} alt="" />)}</div>
}

function Controls({ item }: { item: Item }) {
  const { skipBack, skipForward } = settings.value, isBook = isAudiobook(), halted = playback.isHalted.value, artist = item.ArtistItems?.[0] ?? item.AlbumArtists?.[0], repeat = playback.repeat.value, isShuffled = playback.isShuffled.value, line = artistLine(item)
  const play = <IconButton icon={halted ? 'play' : 'pause'} label={halted ? 'Play' : 'Pause'} size={50} box={66} onClick={togglePlay} />
  return (
    <section class="playing-controls" aria-label="Now playing">
      <div class="playing-name">
        <div>
          <h1>{title(item)}</h1>
          {line && <ArtistLink artist={artist} text={line} />}
        </div>
        <IconButton icon={isFavorite(item) ? 'heartFilled' : 'heart'} label="Favorite" size={24} isOn={isFavorite(item)} onClick={() => setFavorite(!isFavorite(item), item)} />
      </div>
      <SongScrubber />
      <div class={`playing-keys ${isBook ? 'book' : ''}`}>
        {isBook ? (
          <>
            <IconButton icon="rewind" label={`Back ${skipBack} seconds`} size={35} box={54} seconds={skipBack} onClick={() => playback.skip(-skipBack)} />
            {play}
            <IconButton icon="ahead" label={`Forward ${skipForward} seconds`} size={35} box={54} seconds={skipForward} onClick={() => playback.skip(skipForward)} />
          </>
        ) : (
          <>
            <span class={isShuffled ? '' : 'faint'}><IconButton icon="shuffle" label="Shuffle" size={24} isOn={isShuffled} onClick={playback.toggleShuffle} /></span>
            <span>
              <IconButton icon="previous" label="Previous" size={36} box={54} onClick={playback.previous} />
              {play}
              <IconButton icon="next" label="Next" size={36} box={54} onClick={playback.next} />
            </span>
            <span class={repeat === 'RepeatNone' ? 'faint' : ''}><IconButton icon={repeat === 'RepeatOne' ? 'repeatOne' : 'repeat'} label="Repeat" size={24} isOn={repeat !== 'RepeatNone'} onClick={playback.cycleRepeat} /></span>
          </>
        )}
      </div>
    </section>
  )
}

const SPEEDS = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4].map((speed) => [speed, `${speed}×`] as const)
const TIMERS = [[0, 'Off'], [15, '15 min'], [30, '30 min'], [45, '45 min'], [60, '60 min'], [90, '90 min'], [-1, 'End of this']] as const
const timerFor = (minutes: number): SleepTimer => (minutes === 0 ? null : minutes < 0 ? 'end' : { at: Date.now() + minutes * 60_000, minutes })

/** The words, the chapters, what's coming or the options. On a phone the choice between them is further down. */
function Side({ tab, tabs, onTab }: { tab: Tab; tabs?: Tab[]; onTab?: (tab: Tab) => void }) {
  const { nav } = metrics.value, words = playback.lyrics.value?.Lyrics ?? [], canClear = tab === 'Queue' && !!playback.nextEntry.value, sleep = playback.sleepTimer.value
  const contents = () => {
    switch (tab) {
      case 'Queue': return <Queue />
      case 'Chapters': return <Chapters />
      case 'Options': return (
        <div class="playing-options">
          {playback.canChangeSpeed.value && <Option title="Speed"><Choices label="Speed" options={SPEEDS} value={playback.speed.value} onChange={playback.setSpeed} /></Option>}
          <Option title="Sleep timer"><Choices label="Sleep timer" options={TIMERS} value={sleep === null ? 0 : sleep === 'end' ? -1 : sleep.minutes} onChange={(minutes) => playback.setSleepTimer(timerFor(minutes))} /></Option>
        </div>
      )
      // The words of the next song take a moment to come in.
      default: return words.length ? <Words key={playback.entry.value?.key} lines={words} /> : <p class={`no-words ${playback.item.value?.HasLyrics ? 'late' : ''}`}>No lyrics for this song</p>
    }
  }
  return (
    <section class="playing-side">
      {(tabs || canClear) && (
        <div class="playing-tabs">
          {tabs && <div role="tablist" aria-label="Now playing">{tabs.map((one) => <TextOption key={one} title={one} isOn={tab === one} size={nav} role="tab" onClick={() => onTab?.(one)} />)}</div>}
          {canClear && <TextOption title="Clear" size={nav} onClick={playback.clearUpcoming} />}
        </div>
      )}
      <div class="playing-contents" key={tab}>{contents()}</div>
    </section>
  )
}
const Option = ({ title: name, children }: { title: string; children: ComponentChildren }) => <div><h2>{name}</h2>{children}</div>

const chapterNow = computed(() => { const place = (playback.position.value + 0.25) * TICKS; return playback.chapters.value.findLastIndex((one) => (one.StartPositionTicks ?? 0) <= place) })
function Chapters() {
  const box = useRef<HTMLDivElement>(null), now = chapterNow.value
  useLayoutEffect(() => { center(box.current!, now, 'instant') }, [])
  return (
    <div class="playing-scroll" ref={box}>
      {playback.chapters.value.map((chapter, i) => (
        <button type="button" key={i} class={`playing-chapter ${i === now ? 'now' : ''}`} aria-current={i === now || undefined} onClick={() => playback.seek((chapter.StartPositionTicks ?? 0) / TICKS)}>
          <b>{chapter.Name ?? `Chapter ${i + 1}`}</b>{i === now && <Icon name="volume" size={18} />}<span class="numbers">{clock((chapter.StartPositionTicks ?? 0) / TICKS)}</span>
        </button>
      ))}
    </div>
  )
}
/** Brings one line to the middle of what scrolls. */
function center(box: HTMLElement, index: number, behavior: ScrollBehavior) {
  const line = index < 0 ? undefined : box.querySelectorAll<HTMLElement>('button, p')[index]
  if (line) box.scrollTo({ top: line.offsetTop - (box.clientHeight - line.offsetHeight) / 2, behavior })
}

const ROW = 54
function Queue() {
  const box = useRef<HTMLDivElement>(null), entries = playback.queue.value.filter((one) => !one.isIntro), place = (entry: QueueEntry) => playback.queue.value.indexOf(entry)
  useLayoutEffect(() => { box.current!.scrollTop = entries.findIndex((one) => one === playback.entry.value) * ROW }, [])
  return <div class="playing-scroll" ref={box}><SortableList label="Queue" count={entries.length} height={ROW} scroller={box} id={(i) => entries[i].key} onMove={(from, to) => playback.move(place(entries[from]), place(entries[to]))} row={(i) => <QueueRow entry={entries[i]} />} /></div>
}
function QueueRow({ entry: { key, item } }: { entry: QueueEntry }) {
  const owner = client.value, isNow = playback.entry.value?.key === key, second = subtitle(item), song = isAudio(item)
  const { swallow, ...holds } = useItemMenu((x, y) => openAt(x, y, [{ entries: [{ title: 'Remove from queue', run: () => playback.remove(key) }] }], title(item)), !isNow)
  return (
    <button type="button" class={`queued ${isNow ? 'now' : ''}`} aria-current={isNow || undefined} {...holds} onClick={() => { if (!swallow()) playback.jump(key) }}>
      <span class="queued-art" style={{ width: song ? 44 : 78 }}><Cover item={item} art={owner && (song ? poster : wide)(item, owner, 240)} /></span>
      <span class="playing-words"><b>{title(item)}</b>{second && <span>{second}</span>}</span>
      {isNow ? <Icon name="volume" size={18} /> : <span class="numbers">{clock(runtime(item))}</span>}
    </button>
  )
}

/** The words follow the song, and a click on a line goes there. */
function Words({ lines }: { lines: LyricLine[] }) {
  const box = useRef<HTMLDivElement>(null), isFirst = useRef(true), isTimed = lines.some((line) => (line.Start ?? 0) > 0), { reading, height } = metrics.value
  const now = useMemo(() => computed(() => { const place = (playback.position.value + 0.2) * TICKS; return isTimed ? lines.findLastIndex((line) => (line.Start ?? 0) <= place) : -1 }), [lines]).value
  useLayoutEffect(() => { center(box.current!, now, isFirst.current ? 'instant' : 'smooth'); isFirst.current = false }, [now])
  return (
    <div class="playing-scroll words-of-song" ref={box} style={{ fontSize: reading * 1.12, gap: reading * 0.55, paddingBlock: height * 0.28 }}>
      {lines.map((line, i) => (isTimed
        ? <button type="button" key={i} class={i === now ? 'now' : ''} aria-current={i === now || undefined} onClick={() => { if (line.Start != null) playback.seek(line.Start / TICKS) }}>{line.Text || '♪'}</button>
        : <p key={i}>{line.Text || '♪'}</p>))}
    </div>
  )
}
