// Reads PDFs, EPUBs and comics without leaving the app.
import { useEffect, useRef, useState } from 'preact/hooks'
import { title } from '../api/item'
import { ServerError, type Client } from '../api/client'
import type { Item } from '../api/types'
import { client } from '../state/accounts'
import { book, closeBook, isPlayed, setPlayed, userData } from '../state/app'
import { placeIn, savedPlace, savePlace } from '../state/reading'
import { EmptyMessage, Spinner } from '../ui/pieces'
import { ChapterReader } from './chapters'
import { ComicPages } from './comic'
import { chaptersOf } from './epub'
import { Unreadable, isPdf, openArchive, picturesIn, type Files } from './files'
import { Viewer, ViewerBar } from './frame'
import type { PdfBook, PdfPages } from './pdf'

type Opened = { kind: 'pdf'; pdf: PdfBook; Pages: typeof PdfPages; count: number } | { kind: 'pages' | 'chapters'; files: Files; names: string[]; count: number }

/** The whole file. Closing the book gives up on what hasn't come yet. */
async function fetchBook(item: Item, owner: Client, signal: AbortSignal): Promise<Uint8Array> {
  let response: Response
  try { response = await owner.send('GET', `/Items/${item.Id}/Download`, {}, undefined, signal, 120) } catch (error) {
    throw error instanceof ServerError && error.status === 403 ? new ServerError('refused', "Your account isn't allowed to download books.", 403) : error
  }
  const reader = response.body!.getReader(), parts: Uint8Array[] = []
  signal.addEventListener('abort', () => { reader.cancel().catch(() => {}) })
  try { for (let part = await reader.read(); !part.done; part = await reader.read()) parts.push(part.value) } catch { throw new ServerError('unreachable', "Can't reach the server.") }
  const all = new Uint8Array(parts.reduce((sum, one) => sum + one.length, 0))
  let at = 0
  for (const part of parts) { all.set(part, at); at += part.length }
  return all
}
async function openBook(bytes: Uint8Array): Promise<Opened> {
  if (isPdf(bytes)) {
    const { openPdf, PdfPages } = await import('./pdf'), pdf = await openPdf(bytes)
    return { kind: 'pdf', pdf, Pages: PdfPages, count: pdf.pages.length }
  }
  const files = await openArchive(bytes), chapters = await chaptersOf(files)
  if (chapters.length) return { kind: 'chapters', files, names: chapters, count: chapters.length }
  const names = picturesIn(files.names)
  if (!names.length) throw new Unreadable()
  return { kind: 'pages', files, names, count: names.length }
}

/** An arrow with a shaft, so that it isn't taken for the one that leads back out of the book. */
const Arrow = ({ label, line, isDisabled, onClick }: { label: string; line: string; isDisabled: boolean; onClick: () => void }) => (
  <button type="button" class="icon-button" title={label} aria-label={label} disabled={isDisabled} onClick={onClick}><svg class="icon" viewBox="0 0 24 24" aria-hidden><path d={line} /></svg></button>
)

export function BookViewer() {
  const item = useRef(book.value!).current, before = useRef(placeIn(item)).current
  const [opened, setOpened] = useState<Opened | null>(null), [failure, setFailure] = useState(''), [place, setPlace] = useState(0), count = opened?.count ?? 0
  useEffect(() => {
    const stop = new AbortController(), owner = client.value
    let made: Opened | undefined
    if (owner) {
      fetchBook(item, owner, stop.signal).then(openBook).then((found) => {
        made = found
        if (stop.signal.aborted) return found.kind === 'pdf' && found.pdf.close()
        // Without a place of its own, it opens as far along as the server says.
        setPlace(Math.max(0, Math.min(found.count - 1, before?.spot ? parseInt(before.spot) || 0 : Math.floor(savedPlace(item) * found.count))))
        setOpened(found)
      }).catch((error) => { if (!stop.signal.aborted) setFailure(error instanceof ServerError ? error.message : "This book can't be opened.") })
    }
    return () => {
      stop.abort()
      if (made?.kind === 'pdf') made.pdf.close()
      // The page under it says whether there's a place to carry on from, which is only written down by now.
      setTimeout(() => { userData.value = { ...userData.value } })
    }
  }, [])

  const goTo = (next: number) => {
    if (next === place || next < 0 || next >= count) return
    setPlace(next)
    savePlace(item, { share: next / Math.max(1, opened!.kind === 'chapters' ? count : count - 1), spot: String(next) })
    if (count > 1 && next === count - 1 && !isPlayed(item)) setPlayed(true, item)
  }
  const latest = useRef(goTo), now = useRef(place), root = useRef<HTMLDivElement>(null)
  latest.current = goTo
  now.current = place
  const turn = (by: number) => latest.current(now.current + by)
  // A button that can't be pressed any more would keep the keyboard to itself.
  useEffect(() => { if (document.activeElement?.matches('.viewer :disabled')) root.current?.closest<HTMLElement>('.viewer')?.focus() }, [place])

  const onKey = (event: KeyboardEvent) => {
    if (event.key === 'Escape') closeBook()
    else if (event.key === 'ArrowRight') turn(1)
    else if (event.key === 'ArrowLeft') turn(-1)
    else return false
    return true
  }
  return (
    <Viewer label={title(item)} class="book-viewer" onKey={onKey}>
      <div class="reader" ref={root}>
        {!opened ? <div class="middle">{failure ? <EmptyMessage text={failure} /> : <Spinner size={34} />}</div> : (
          <div class="fill appears">
            {opened.kind === 'pdf' ? <opened.Pages book={opened.pdf} place={place} onPlace={(next) => latest.current(next)} />
              : opened.kind === 'pages' ? <ComicPages files={opened.files} pages={opened.names} place={place} onTurn={turn} />
                : <ChapterReader title={title(item)} files={opened.files} chapters={opened.names} place={place} start={before?.spot} onPlace={(next) => latest.current(next)} onSpot={(spot, depth) => savePlace(item, { share: (now.current + depth) / count, spot })} />}
          </div>
        )}
      </div>
      <ViewerBar title={title(item)} onBack={closeBook}>
        <span class="space" />
        {count > 1 && (
          <>
            <Arrow label="Previous" line="M19.500 12h-15M11 5.500 4.500 12l6.500 6.500" isDisabled={place === 0} onClick={() => turn(-1)} />
            <span class="count numbers">{place + 1} of {count}</span>
            <Arrow label="Next" line="M4.500 12h15M13 5.500l6.500 6.500-6.500 6.500" isDisabled={place >= count - 1} onClick={() => turn(1)} />
          </>
        )}
      </ViewerBar>
    </Viewer>
  )
}
