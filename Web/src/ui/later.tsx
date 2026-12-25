import type { ComponentType } from 'preact'
import { useEffect, useState } from 'preact/hooks'
import { show } from '../state/app'

/** A part of the app that's fetched when it's first needed. */
export function later<P extends object>(load: () => Promise<ComponentType<P>>): ComponentType<P> {
  let made: ComponentType<P> | null = null
  return function Later(props: P) {
    const [, setReady] = useState(false)
    useEffect(() => {
      if (made) return
      let isOver = false
      load().then((found) => { made = found; if (!isOver) setReady(true) }, () => {
        if (isOver) return
        // After an update the old parts are gone from the server.
        show('Bloom was updated.', [{ title: 'Reload', run: () => location.reload() }])
      })
      return () => { isOver = true }
    }, [])
    const Made = made
    return Made && <Made {...props} />
  }
}
