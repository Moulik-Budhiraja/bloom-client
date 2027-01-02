import { useEffect, useLayoutEffect, useRef, useState } from 'preact/hooks'
import { pathFor } from '../api/listing'
import type { Client } from '../api/client'
import { title } from '../api/item'
import type { Item } from '../api/types'
import { kindLine, listingGroups, matching, rememberResult } from '../pages/search'
import { client } from '../state/accounts'
import { go, notice, open } from '../state/app'
import { owned, together } from '../state/discovery'
import { sizeChoice } from '../state/downloads'
import { useLoaded } from '../state/pages'
import * as remembered from '../state/remembered'
import { titlesRequest } from '../state/requests'
import { leaveLayers, page } from '../state/router'
import { searchSeerr, seerrUser } from '../state/seerr'
import { ahead } from './ahead'
import { artOf, pixels, shapeOf } from './art'
import { Icon } from './icons'
import { menu } from './menu'
import { Cover } from './picture'
import { Spinner } from './pieces'

interface Result { id: string; name: string; item?: Item }
const result = (item: Item): Result => ({ id: pathFor(item) || item.Id, name: title(item), item })

export function QuickSearch() {
  const [visible, set] = useState(false), current = page.value.key
  const blocked = !!sizeChoice.value || !!notice.value?.answers.length || notice.value?.placeholder != null
  useLayoutEffect(() => { set(false) }, [current, blocked])
  useEffect(() => {
    function key(event: KeyboardEvent) {
      if (event.isComposing || event.altKey || event.shiftKey || !(event.metaKey || event.ctrlKey) || event.key.toLowerCase() !== 'k') return
      if (blocked || menu.peek() || (!visible && document.querySelector('dialog[open]'))) return
      event.preventDefault()
      event.stopImmediatePropagation()
      if (!event.repeat) set(!visible)
    }
    window.addEventListener('keydown', key, true)
    return () => window.removeEventListener('keydown', key, true)
  }, [visible, blocked])
  return visible && !blocked && client.value ? <Panel close={() => set(false)} owner={client.value} /> : null
}

function Panel({ close, owner }: { close: () => void; owner: Client }) {
  const panel = useRef<HTMLDialogElement>(null), input = useRef<HTMLInputElement>(null), list = useRef<HTMLDivElement>(null)
  const [hovered, hover] = useState<string | null>(null)
  const [text, type] = useState(''), term = text.trim(), [choice, select] = useState(''), [slow, progress] = useState(false)
  const [answer, update] = useState({ term: '', rows: [] as Result[], failed: false })
  const submitted = useRef(''), previousChoice = useRef(''), catalog = useLoaded(titlesRequest).value, connected = !!seerrUser.value
  const recent = remembered.memory.value.recent, ids = recent.flatMap((entry) => entry.item ?? []).join()
  const { value: items } = useLoaded<Item[]>(ids ? { key: 'recent/' + ids, fetch: async (from) => (await from.items({ ids, enableTotalRecordCount: false })).Items } : null)
  const history: Result[] = recent.map((entry) => ({ id: remembered.idOf(entry), name: entry.words ?? entry.name ?? '', item: entry.item ? items?.find((item) => item.Id === entry.item) ?? { Id: entry.item, Name: entry.name, Type: entry.type } : undefined }))
  const waiting = !!term && term !== answer.term
  const rows = term && answer.term ? answer.rows : history
  const index = Math.max(0, rows.findIndex((row) => row.id === (waiting ? previousChoice.current : choice)))
  const selected = rows[index]
  function change(words: string) {
    submitted.current = ''
    if (!waiting) previousChoice.current = choice
    select(''); type(words)
    if (!words.trim()) update({ term: '', rows: [], failed: false })
  }
  function choose(row?: Result) {
    if (waiting) { submitted.current = term; return }
    if (!row || client.peek() !== owner) return
    if (!row.item) { change(row.name); input.current?.focus(); return }
    rememberResult(row.item, term)
    close()
    leaveLayers().then(() => { if (client.peek() === owner) open(row.item!) })
  }
  useLayoutEffect(() => {
    const dialog = panel.current!
    dialog.showModal()
    input.current?.focus()
    remembered.refresh()
    return () => dialog.close()
  }, [])
  useLayoutEffect(() => {
    if (waiting || !selected || input.current?.value.trim() !== term) return
    if (submitted.current === term && term) { submitted.current = ''; choose(selected); return }
    list.current?.children[index]?.scrollIntoView({ block: 'nearest' })
  }, [index, selected?.id, waiting, term])
  const preview = (rows.find((row) => row.id === hovered) ?? selected)?.item
  useLayoutEffect(() => {
    const item = preview
    if (waiting || !item || item.Seerr) return
    ahead.point(item)
    return () => ahead.leave(item)
  }, [waiting, preview?.Id])
  useEffect(() => {
    if (!term) return
    const local = matching(term, catalog ?? []), resolve = owned(catalog ?? [])
    const controller = new AbortController(), signal = controller.signal
    let library: Item[] = [], artists: Item[] = [], beyond: Item[] = [], failed = false, answered = false
    const show = (done = false) => {
      if (signal.aborted || owner !== client.peek()) return
      const listings = connected ? listingGroups(term, beyond).flatMap((one) => one.items) : beyond
      const found = together([...local, ...library, ...artists, ...listings.map(resolve)])
      if (done || found.length && (local.length || answered)) update({ term, rows: found.map(result), failed })
    }
    if (local.length) show()
    const timer = setTimeout(async () => {
      const query = { searchTerm: term, recursive: true, includeItemTypes: 'Movie,Series,BoxSet,Episode,Video,MusicVideo,MusicAlbum,Audio,Playlist,Book,AudioBook,LiveTvChannel', limit: 24, fields: 'ProviderIds' }
      await Promise.allSettled([
        owner.items(query, signal).then((value) => { library = value.Items }, () => { failed = true }).then(() => { answered = true; show() }),
        owner.artists(undefined, false, { searchTerm: term, limit: 6 }, signal).then((value) => { artists = value.Items; show() }),
        (connected ? searchSeerr(term, 1, signal) : owner.people(term, 6, signal)).then((items) => { beyond = items; show() }, () => { if (connected) failed = true }),
      ])
      show(true)
    }, 75)
    return () => { clearTimeout(timer); controller.abort() }
  }, [owner, term, catalog, connected])
  useEffect(() => {
    progress(false)
    if (waiting) { const timer = setTimeout(() => progress(true), 300); return () => clearTimeout(timer) }
  }, [waiting, term])

  return <dialog class="quick" aria-label="Quick Search" ref={panel} onCancel={close} onClick={(event) => {
    if (event.target === panel.current) close()
  }} onKeyDown={(event) => {
    event.stopPropagation()
    if (event.isComposing) return
    if ((event.metaKey || event.ctrlKey) && !event.altKey && !event.shiftKey && event.key.toLowerCase() === 'f' && (matchMedia('(display-mode: standalone)').matches || document.fullscreenElement)) {
      event.preventDefault(); close(); go({ page: 'search', focus: true }); return
    }
    if (event.key === 'Escape') { event.preventDefault(); close() }
    if (event.key === 'Enter') { event.preventDefault(); choose(selected) }
    if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
      event.preventDefault()
      if (waiting || !rows.length) return
      submitted.current = ''
      select(rows[Math.min(rows.length - 1, Math.max(0, index + (event.key === 'ArrowDown' ? 1 : -1)))].id)
    }
  }}>
    <div class="quick-field">
      <Icon name="search" size={25} />
      <input class="field" role="combobox" aria-label="Quick Search" aria-autocomplete="list" aria-controls="quick-results" aria-expanded={!!rows.length} aria-activedescendant={!waiting && selected ? 'match-' + index : undefined}
        placeholder="Search" value={text} ref={input} autoComplete="off" spellcheck={false} onInput={(event) => change(event.currentTarget.value)} />
      {waiting && slow && <Spinner size={18} />}
    </div>
    <div id="quick-results" ref={list} role="listbox" aria-label="Matches" aria-busy={waiting} inert={waiting} class={waiting && slow ? 'slow' : ''}>
      {rows.map((row, i) => {
        const item = row.item
        return <div key={row.id} role="option" aria-selected={i === index} id={'match-' + i} onPointerEnter={() => hover(row.id)} onPointerLeave={() => hover(null)} onMouseDown={(event) => event.preventDefault()} onClick={() => choose(row)}>
          <span class="quick-art">{item ? <Cover item={item} art={artOf(item, shapeOf(item), owner, pixels(40))} /> : <Icon name="search" size={21} />}</span>
          <span class="words"><b>{row.name}</b>{item && <span>{kindLine(item)}</span>}</span>
          {i === index && <span aria-hidden="true">↵</span>}
        </div>
      })}
    </div>
    {!!term && !rows.length && (!waiting || slow) && <p role="status">{waiting ? 'Searching…' : answer.failed ? 'Couldn’t finish searching.' : 'No results'}</p>}
  </dialog>
}
