import type { ComponentType } from 'preact'
import { useEffect, useState } from 'preact/hooks'
import { Client } from '../api/client'
import { libraryChanged, show } from '../state/app'
import { revision } from '../state/pages'
import { EmptyMessage } from './pieces'
import { PageScroll } from './scroll'

const parts: (() => Promise<unknown>)[] = []
/** Gets the rest of the app once nothing else is going on, so that a page or the player opens without waiting for it. */
export async function fetchLater() { if (!(navigator as any).connection?.saveData) for (const load of parts) await load().catch(() => {}) }

/** A part of the app that's fetched when it's first needed. */
export function later<P extends object>(load: () => Promise<ComponentType<P>>, isPage = false): ComponentType<P> {
  let made: ComponentType<P> | null = null
  const fetch = () => load().then((found) => { made = found })
  parts.push(fetch)
  return function Later(props: P) {
    const [, setReady] = useState(false), [failure, setFailure] = useState<string | null>(null), now = revision.value
    // It asks again whenever the server is back.
    useEffect(() => {
      if (made) return
      let isOver = false
      fetch().then(() => { if (!isOver) setReady(true) }, async () => {
        const isThere = await new Client().publicInfo().then(() => true, () => false)
        if (isOver) return
        // After an update the old parts are gone from the server.
        if (isThere) return show('Bloom was updated.', [{ title: 'Reload', run: () => location.reload() }])
        if (isPage) setFailure("Can't reach the server."); else show("Can't reach the server.")
      })
      return () => { isOver = true }
    }, [now])
    const Made = made
    if (Made) return <Made {...props} />
    return failure ? <PageScroll><div class="inset-x"><EmptyMessage text={failure} button="Try again" onClick={libraryChanged} /></div></PageScroll> : null
  }
}
