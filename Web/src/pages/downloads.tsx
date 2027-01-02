import { useEffect, useLayoutEffect, useRef, useState } from 'preact/hooks'
import { bytes, left } from '../api/format'
import { episodeCode, isAudio, isBook, isLookedAt, isPhoto, subtitle, title } from '../api/item'
import { playback } from '../player/playback'
import { open, openId, play as view, saveAction } from '../state/app'
import { activeDownload, canSave, companions, downloadGroups, downloadName, downloads, finishChoice, pauseDownload, removeDownload, sizeChoice, streaming, type Download, type DownloadGroup } from '../state/downloads'
import { usePageTitle } from '../state/pages'
import { openItemMenu, useItemMenu } from '../ui/card'
import { Icon } from '../ui/icons'
import { takeKeys } from '../ui/keys'
import { isCompact } from '../ui/metrics'
import { Cover } from '../ui/picture'
import { EmptyMessage, IconButton, PageTitle, RowTitle, TextOption } from '../ui/pieces'
import { PageScroll } from '../ui/scroll'
import '../styles/downloads.css'

export function DownloadsPage() {
  usePageTitle('Downloads')
  const all = downloads.value, groups = downloadGroups(all)
  const here = all.filter((one) => one.complete).map((entry) => ({ title: title(entry.item), entry, items: [entry] }))
  return <PageScroll>
    <div class="stack inset-x downloads-page">
      <PageTitle text="Downloads" />
      {!all.length && <EmptyMessage text={canSave() ? 'Movies, episodes and music you download play here without a connection.' : 'Open Bloom in a browser with offline storage over HTTPS to keep downloads.'} />}
      <Section heading="In progress" items={groups.filter((one) => !one.entry.error)} />
      <Section heading="Needs attention" items={groups.filter((one) => one.entry.error)} />
      <Section heading="In this browser" amount={bytes(here.reduce((total, one) => total + one.entry.bytes, 0))} items={here} />
    </div>
  </PageScroll>
}
function Section({ heading, items, amount }: { heading: string; items: DownloadGroup[]; amount?: string }) {
  if (!items.length) return null
  return <section>
    <div class="download-heading"><RowTitle text={heading} />{amount && <span>{amount}</span>}</div>
    {items.map((group) => <DownloadRow key={group.items.length > 1 ? group.entry.item.SeriesId || group.entry.item.AlbumId : group.entry.file} {...group} />)}
  </section>
}
function DownloadRow({ entry, items, title: name }: DownloadGroup) {
  const { item, complete, error, paused, file } = entry
  const group = items.length > 1
  const { swallow, ...menu } = useItemMenu((x, y) => openItemMenu(item, x, y, { canSelect: false }), !complete)
  const [url, setUrl] = useState('')
  useEffect(() => {
    if (!entry.cover) { setUrl(''); return }
    const url = URL.createObjectURL(entry.cover)
    setUrl(url)
    return () => URL.revokeObjectURL(url)
  }, [file, !!entry.cover])
  const start = () => {
    if (swallow()) return
    if (!complete && isAudio(item) && item.AlbumId) return openId(item.AlbumId, 'MusicAlbum', item.Album)
    if (group) return openId(item.SeriesId, 'Series', name)
    if (!complete) return void open(item)
    if (isLookedAt(item)) return view(item)
    // A saved file plays on the device that has it even if a remote player is selected.
    const all = companions(item)
    playback.playList(all, all.findIndex((one) => one.Id === item.Id))
  }
  const remove = () => saveAction(item).run?.()
  const play = isPhoto(item) ? 'Open' : isBook(item) && !isAudio(item) ? 'Read' : 'Play'
  return <div class={`download-row ${complete ? 'saved' : 'loading'}`}>
    <button class="download-item" {...menu} onClick={start} aria-label={`${complete ? play : 'Open'} ${name}`}>
      <span class={`download-cover ${isAudio(item) ? 'square' : ''}`}>
        <Cover item={item} art={url ? { url } : null} />
        {complete && play === 'Play' && <Icon name="play" size={21} />}
      </span>
      <span class="download-text">
        <strong>{name}</strong>
        <span>{group ? items.length + (isAudio(item) ? ' songs' : ' episodes') : [subtitle(item), entry.size?.name, complete && bytes(entry.bytes)].filter(Boolean).join(' · ')}</span>
      </span>
    </button>
    {!complete && <div class="download-details"><Progress entry={entry} />{group && <Files items={items} />}</div>}
    <span class="download-actions">
      {complete ? isCompact.value ? <IconButton icon="close" label="Remove download" onClick={remove} /> : <TextOption title="Remove" onClick={remove} /> : <>
        {!items.some((one) => one.size) || error ? <IconButton icon={error ? 'reload' : paused ? 'play' : 'pause'} label={error ? 'Try again' : paused ? 'Resume download' : 'Pause download'} onClick={() => pauseDownload(items.filter((one) => !!one.error === !!error), !paused && !error)} /> : null}
        <IconButton icon="close" label="Cancel download" onClick={() => removeDownload(items)} />
      </>}
    </span>
  </div>
}
function Files({ items }: { items: Download[] }) {
  const [expanded, expand] = useState(false), failed = items.filter((one) => one.error)
  const shown = items.filter((one) => one.error || one.bytes || one.file === activeDownload.value?.file)
  return <>
    {(expanded ? items : shown).map((one) => {
      const name = episodeCode(one.item) || title(one.item)
      return <div class="download-part" key={one.file}>
        <span>{name}</span>
        {one.error ? <IconButton icon="reload" size={14} box={32} label={'Retry ' + name} onClick={() => pauseDownload(one, false)} /> : one.paused ? 'Paused' : one.retryAt ? 'Waiting for the server' : Math.floor(100 * one.progress) + '%'}
        <IconButton icon="close" size={13} box={32} label={'Cancel ' + name} onClick={() => removeDownload(one)} />
      </div>
    })}
    {failed.length > 1 && failed.length < items.length && <TextOption title="Retry failed downloads" padding={0} onClick={() => pauseDownload(failed, false)} />}
    {shown.length < items.length && <TextOption title={expanded ? 'Show less' : items.length - shown.length + ' more queued'} padding={0} onClick={() => expand(!expanded)} />}
  </>
}
const remaining = (seconds: number) => seconds < 60 ? Math.ceil(seconds) + ' sec left' : left(seconds)
function Progress({ entry }: { entry: Download }) {
  const active = activeDownload.value?.file === entry.file, speed = active ? activeDownload.value!.speed : 0
  const { total, bytes: received, progress, size } = entry, percent = Math.min(99, Math.floor(100 * progress))
  const status = entry.error ?? (entry.paused ? 'Paused' : entry.retryAt ? 'Waiting for the server' : size && streaming.value ? 'After playback' : active ? size ? 'Converting' : 'Downloading' : 'Queued')
  return <div class="download-reading numbers">
    <strong><span>{status}</span>{total > 0 && <span>{percent}%</span>}</strong>
    <progress max={1} value={total || !active ? progress : undefined} aria-label={status} />
    <span><span>{bytes(received)}{total > 0 && !size ? ' of ' + bytes(total) : ''}</span>
      {speed > 0 && <span>{bytes(speed)}/s{!size && total > received && ' · ' + remaining((total - received) / speed)}</span>}
    </span>
  </div>
}

export function SizeOptions() {
  const choice = sizeChoice.value, panel = useRef<HTMLDialogElement>(null)
  useLayoutEffect(() => {
    if (!choice) return
    panel.current?.showModal()
    return takeKeys(() => false)
  }, [choice])
  if (!choice) return null
  const { items, options, free } = choice
  return <dialog ref={panel} class="download-options" aria-labelledby="download-title" onCancel={(event) => { event.preventDefault(); finishChoice() }} onClick={(event) => { if (event.currentTarget === event.target) finishChoice() }}>
    <div class="inset-x">
      <div class="download-heading">
        <h2 id="download-title">Download {downloadName(items)}</h2>
        {free != null && <span>{bytes(free)} free</span>}
        <TextOption title="Cancel" padding={0} onClick={() => finishChoice()} />
      </div>
      <div class="download-sizes">
        {options.map((one) => <button key={one.name} disabled={free != null && one.bytes > free} onClick={() => finishChoice(one)}>
          <strong>{one.name}</strong>
          {!!one.bytes && <span>{one.conversions ? 'About ' : ''}{bytes(one.bytes)}</span>}
        </button>)}
      </div>
    </div>
  </dialog>
}
