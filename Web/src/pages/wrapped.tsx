// The year in review. The show itself is the same on every device, and lives in Wrapped/.
import { useEffect, useRef } from 'preact/hooks'
import { useSignalEffect } from '@preact/signals'
import { withQuery } from '../api/client'
import { playback } from '../player/playback'
import { sync } from '../player/syncplay'
import { client, current } from '../state/accounts'
import { canHover } from '../state/device'
import { back, pageTitle, replace } from '../state/router'
import { Viewer } from '../viewers/frame'
import moments from '../wrapped/moments.json'
import { isWrappedSeason } from '../wrapped/season.js'
import { Story, type Host, type Moments } from '../wrapped/story.js'

const KEYS: Record<string, Parameters<Story['key']>[0]> = { ArrowLeft: 'left', ArrowRight: 'right', ArrowUp: 'up', ArrowDown: 'down', Enter: 'ok', ' ': 'space', m: 'mute', M: 'mute' }

async function save(picture: Blob, name: string) {
  const file = new File([picture], name, { type: picture.type })
  if (!canHover && navigator.canShare?.({ files: [file] })) return navigator.share({ files: [file] })
  const link = document.createElement('a')
  link.href = URL.createObjectURL(file)
  link.download = name
  link.click()
  setTimeout(() => URL.revokeObjectURL(link.href), 60_000)
}

export function WrappedPage() {
  const root = useRef<HTMLDivElement>(null), story = useRef<Story | null>(null), owner = client.value
  useEffect(() => {
    if (!owner) return
    // Signing in or loading this page can take until after midnight.
    if (!isWrappedSeason()) return replace({ page: 'home' })
    pageTitle.value = 'Wrapped'
    const host: Host = {
      user: owner.userId, name: current.value?.userName ?? '', device: owner.deviceId, moments: moments as Moments, save,
      // The server makes the first piece of a scene when it's asked for.
      fetch: (path, query) => owner.send('GET', path, query, undefined, undefined, 60),
      remove: (path, query) => owner.remove(path, query),
      picture: (path, query = {}) => withQuery(owner.base + path, query),
      // Two songs at once are one too many.
      began: () => { if (!playback.isActive.value) return; if (sync.isShared.value) playback.stop(); else playback.pause() },
      close: back,
    }
    const made = story.current = new Story(root.current!, host)
    return () => { made.destroy(); story.current = null }
  }, [owner])
  // Something that another device starts here goes first.
  useSignalEffect(() => { if (playback.isActive.value && !playback.isPaused.value) story.current?.sleep() })

  const onKey = (event: KeyboardEvent) => {
    if (event.key === 'Escape') { back(); return true }
    const key = KEYS[event.key]
    return !!key && !!story.current?.key(key)
  }
  return <Viewer label="Wrapped" class="wrapped-viewer" onKey={onKey}><div ref={root} /></Viewer>
}
