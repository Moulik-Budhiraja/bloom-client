import { useEffect, useLayoutEffect, useRef, useState } from 'preact/hooks'
import { longDate } from '../api/format'
import { date, title } from '../api/item'
import type { Item } from '../api/types'
import { client } from '../state/accounts'
import { actionsFor, go, openTrailer, show } from '../state/app'
import { owned } from '../state/discovery'
import { useLoaded, usePageTitle } from '../state/pages'
import { addLayer, dropLayer, lookUp, page, replace } from '../state/router'
import { canAskAgain, canRequest, choicesFor, connectSeerr, copyInLibrary, distinct, getListing, knownFor, latestRequest, listed, markFor, pathFor, requestId, requestsEnabled, requestTitle, seerrGet, seerrUser, type SeerrTitle, type SeerrUser } from '../state/seerr'
import { tasteCatalog } from '../state/taste'
import { ActionLine } from '../ui/action-line'
import { pixels, poster } from '../ui/art'
import { Enlargeable } from '../ui/enlargeable'
import { Icon } from '../ui/icons'
import { takeKeys } from '../ui/keys'
import { LongText } from '../ui/long-text'
import { metrics } from '../ui/metrics'
import { Cover } from '../ui/picture'
import { EmptyMessage, IconButton, PageTitle, SolidButton, Spinner, TextOption } from '../ui/pieces'
import { Row } from '../ui/rows'
import { PageScroll } from '../ui/scroll'
import { TasteButtons } from './taste'
import { Title } from './title'
import '../styles/request.css'

export function RequestPage({ id }: { id: string }) {
  const [retry, setRetry] = useState(0), enabled = requestsEnabled.value
  const { value, failure } = useLoaded(enabled ? { key: 'request/' + id, fetch: async (owner, stop) => {
    const here = page.peek()
    const item = await getListing(id)
    // Redirect only for a fresh match. A copy saved on an earlier visit can have gone away.
    if (!stop.aborted && owner === client.peek() && here === page.peek()) {
      const copy = await copyInLibrary(item).catch(() => null)
      if (copy && !stop.aborted && owner === client.peek() && here === page.peek()) replace({ page: 'title', id: copy.Id })
    }
    return item
  } } : null, { age: 0, depends: retry + '/' + latestRequest.value, every: id.startsWith('person-') ? undefined : 30 })
  const item = value ?? lookUp('tmdb/' + id.replace('-', '/'))
  usePageTitle(item?.Name)
  const again = () => { if (enabled) { connectSeerr(true); setRetry(retry + 1) } else go({ page: 'settings', account: true }) }
  if (!value || !enabled) return <PageScroll><div class="inset-x">
    {failure || !enabled ? <EmptyMessage text={!enabled ? 'Requests are off in this browser.' : failure!} button={enabled ? 'Try again' : 'Settings'} onClick={again} />
      : <div class="empty"><Spinner /></div>}
  </div></PageScroll>
  return value.Type === 'Person' ? <Person item={value} /> : <Title item={value}><Collection item={value} /></Title>
}

function Collection({ item }: { item: Item }) {
  const { poster: width } = metrics.value, collection = item.Seerr?.collection
  const { value } = useLoaded(collection?.id ? { key: 'parts/' + collection.id, fetch: async (from) => {
    const [info, catalog] = await Promise.all([seerrGet<{ parts?: SeerrTitle[] }>('/collection/' + collection.id), tasteCatalog(from).catch(() => [])])
    const items = distinct((info.parts ?? []).sort((a, b) => (a.releaseDate || '9').localeCompare(b.releaseDate || '9')).map((one) => listed(one)))
    return items.map(owned(catalog))
  } } : null)
  const others = value?.filter((one) => pathFor(one) !== pathFor(item))
  return others?.length ? <Row title={collection?.name || 'Collection'} items={others} width={width} card={(one) => ({ item: one, width, shape: 'poster' })} /> : null
}

function Person({ item }: { item: Item }) {
  const { value } = useLoaded({ key: 'known/' + item.Id, fetch: async (from) => {
    const [work, catalog] = await Promise.all([knownFor(item), tasteCatalog(from).catch(() => [])])
    return work.map(owned(catalog))
  } })
  const born = date(item.PremiereDate), died = date(item.EndDate), owner = client.value, { poster: width, gap } = metrics.value
  const picture = item.Seerr!.profilePath
  return <PageScroll><div class="stack">
    <div class="person-top inset-x" style={{ gap: gap * 1.6 }}>
      {owner && picture && <Enlargeable title={title(item)} style={{ width, height: width * 1.5 }}><Cover item={item} art={poster(item, owner, pixels(width))} position="top" isEager /></Enlargeable>}
      <div>
        <div class="person-name"><PageTitle text={title(item)} /><TasteButtons category={{ kind: 'person', key: String(item.Seerr!.id), name: title(item), picture }} /></div>
        {born && <p class="soft">{died ? longDate(born) + ' to ' + longDate(died) : 'Born ' + longDate(born)}</p>}
        {item.Overview && <LongText text={item.Overview} />}
      </div>
    </div>
    {['Movie', 'Series'].map((kind) => {
      const items = value?.filter((one) => one.Type === kind)
      return items?.length ? <Row key={kind} title={kind === 'Movie' ? 'Movies' : 'Shows'} items={items} width={width} card={(one) => ({ item: one, shape: 'poster', width })} /> : null
    })}
  </div></PageScroll>
}

const transfers = () => go({ page: 'transfers' })
function useOrder(item: Item) {
  const [again, setAgain] = useState(false)
  const [busy, setBusy] = useState(false), [choosing, setChoosing] = useState(false), owner = client.value
  const order = async (seasons?: number[], recover = false) => {
    if (busy || !owner || owner !== client.peek()) return
    setBusy(true)
    try {
      const response = await requestTitle(item, seasons, recover)
      if (owner === client.peek()) show(response.status === 1 ? 'Waiting for approval' : 'Requested ' + title(item), [{ title: 'Server downloads', run: transfers }], 6)
    } catch (error) { if (owner === client.peek()) show((error as Error).message) }
    finally { setBusy(false) }
  }
  const choose = () => { if (!choosing) { setChoosing(true); addLayer('seasons', () => { setChoosing(false); setAgain(false) }) } }
  const askAgain = () => {
    if (item.Type !== 'Series') return order(undefined, true)
    setAgain(true)
    choose()
  }
  const close = () => dropLayer('seasons')
  const choice = again && item.Seerr ? { ...item, Seerr: { ...item.Seerr, mediaInfo: undefined } } : item
  const panel = choosing && seerrUser.value && <Seasons item={choice} user={seerrUser.value} close={close} request={(seasons) => { close(); order(seasons, again) }} />
  return { busy, choose, order, panel, askAgain }
}

/** Available shows can still be missing seasons. */
export function SeasonRequests({ item }: { item: Item }) {
  const user = seerrUser.value, id = requestId(item)
  const { value } = useLoaded(id && canRequest(user, true) ? { key: 'seasonChoices/' + id, fetch: () => getListing(id) } : null, { depends: String(latestRequest.value) })
  const { busy, choose, panel } = useOrder(value ?? item)
  if (!value || !user || value.Seerr?.mediaInfo?.status === 5 || !choicesFor(value.Seerr!, user).some((one) => !one.state)) return null
  return <><IconButton icon="plus" label="Request seasons" box={48} isDisabled={busy} onClick={choose} />{panel}</>
}

export function RequestActions({ item }: { item: Item }) {
  const { busy, choose, order, panel, askAgain } = useOrder(item), user = seerrUser.value, isShow = item.Type === 'Series'
  const [checking, setChecking] = useState(false)
  const owner = client.value, mark = markFor(item), info = item.Seerr!, isWide = metrics.value.isCompact, trailer = item.RemoteTrailers?.[0]?.Url
  const available = !!user && canRequest(user, isShow) && mark !== 'Available' && (isShow ? info.mediaInfo?.status !== 5 && choicesFor(info, user).some((one) => !one.state) : mark === '+')
  const check = async () => {
    const here = page.peek()
    setChecking(true)
    const copy = await copyInLibrary(item).catch(() => undefined)
    setChecking(false)
    if (owner !== client.peek() || here !== page.peek()) return
    if (copy === undefined) return show('Bloom couldn’t check the library.')
    if (copy) replace({ page: 'title', id: copy.Id })
    else if (canAskAgain(item, user)) show('Clear Seerr’s old record for ' + title(item) + ' and request it again?', [
      { title: isShow ? 'Choose seasons' : 'Request again', run: () => { if (here === page.peek()) askAgain() } }, { title: 'Cancel', run: () => {} },
    ])
    else show('This title isn’t in your library yet.')
  }
  const status = mark === 'Pending' ? 'Waiting for approval' : mark === 'Failed' ? 'Request failed' : mark === 'Available' ? 'Check library' : mark
  const buttons = <>
    {available && mark !== '+' && <IconButton icon="download" label="Server downloads" box={48} onClick={transfers} />}
    {trailer && <IconButton icon="clapper" label="Trailer" box={48} onClick={() => openTrailer(trailer)} />}
    {!!actionsFor(item, { onPage: true }).length && <ActionLine item={item} onPage />}
  </>
  return <div class="actions">
    {available || busy ? <SolidButton title={busy ? 'Sending request…' : isShow ? 'Request seasons' : 'Request'} icon="plus" isWide={isWide} isDisabled={busy} onClick={isShow ? choose : () => order()} />
      : mark !== '+' ? <SolidButton title={checking ? 'Checking…' : status} isWide={isWide} isDisabled={checking} onClick={mark === 'Available' ? check : transfers} />
      : !user ? <TextOption title="Requests settings" onClick={() => go({ page: 'settings', account: true })} /> : <span class="soft">Not available to request</span>}
    {isWide ? <div class="spread">{buttons}</div> : buttons}
    {panel}
  </div>
}

function Seasons({ item, user, request, close }: { item: Item; user: SeerrUser; request: (seasons: number[]) => void; close: () => void }) {
  const choices = choicesFor(item.Seerr!, user), available = choices.filter((one) => !one.state).map((one) => one.number)
  const whole = user.partialRequestsEnabled === false, dialog = useRef<HTMLDialogElement>(null)
  const first = available.find((one) => one > 0) ?? available[0]
  const [chosen, setChosen] = useState(whole ? available : [first])
  const selected = chosen.filter((one) => available.includes(one))
  const toggle = (n: number) => setChosen(selected.includes(n) ? selected.filter((one) => one !== n) : [...selected, n])
  useLayoutEffect(() => {
    const element = dialog.current!
    element.showModal()
    element.querySelector<HTMLButtonElement>('[aria-pressed=true]')?.focus()
    return () => element.close()
  }, [])
  useEffect(() => takeKeys((event) => { if (event.key !== 'Escape') return false; close(); return true }), [])
  return <dialog ref={dialog} class="seasons-panel" aria-labelledby="seasons-heading" onCancel={(event) => { event.preventDefault(); close() }} onClick={(event) => { if (event.target === dialog.current) close() }}>
    <section class="inset-x">
      <h2 class="row-title" id="seasons-heading">Request {title(item)}</h2>
      <div class="season-list">{choices.map(({ number, name, episodes, state }) => {
        const picked = selected.includes(number)
        return <button type="button" key={number} aria-pressed={picked} disabled={whole || !!state} onClick={() => toggle(number)}>
          {!state && <span class="season-check">{picked && <Icon name="check" size={16} />}</span>}
          <span>{name}<small>{state ?? (episodes ? episodes === 1 ? '1 episode' : episodes + ' episodes' : 'Not out yet')}</small></span>
        </button>
      })}</div>
      <div class="season-controls">
        <SolidButton title={'Request ' + selected.length + (selected.length === 1 ? ' season' : ' seasons')} isDisabled={!selected.length} onClick={() => request(selected.sort((a, b) => a - b))} />
        <TextOption title="Cancel" onClick={close} />
        {!whole && available.length > 1 && <TextOption title="All seasons" isOn={selected.length === available.length} onClick={() => setChosen(selected.length === available.length ? [first] : available)} />}
      </div>
    </section>
  </dialog>
}
