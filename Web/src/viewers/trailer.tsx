import { useEffect, useLayoutEffect, useRef } from 'preact/hooks'
import { closeTrailer, trailer } from '../state/app'
import { TextOption } from '../ui/pieces'
import { Viewer, ViewerBar } from './frame'

export function youTubeId(address: string): string | null {
  let url: URL
  try { url = new URL(address) } catch { return null }
  const host = url.hostname.toLowerCase(), parts = url.pathname.split('/').filter(Boolean)
  const id = /(^|\.)youtu\.be$/.test(host) ? parts[0]
    : /(^|\.)youtube\.com$/.test(host) ? url.searchParams.get('v') ?? (['embed', 'shorts'].includes(parts[0]) ? parts.at(-1) : null) : null
  return id && /^[\w-]{6,20}$/.test(id) ? id : null
}

const PLAYER = 'https://www.youtube-nocookie.com'
/** Opens it in a tab of its own, and says whether the browser let it. */
function openTab(address: string): boolean {
  if (!/^https?:/i.test(address)) return true
  const tab = window.open(address, '_blank')
  if (tab) tab.opener = null
  return !!tab
}

export function TrailerViewer() {
  const address = useRef(trailer.value!).current, id = youTubeId(address), frame = useRef<HTMLIFrameElement>(null), isPlaying = useRef(true)
  const leave = () => { if (openTab(address)) closeTrailer() }
  useEffect(() => { if (!id) leave() }, [])

  const tell = (message: object) => frame.current?.contentWindow?.postMessage(JSON.stringify(message), PLAYER)
  useLayoutEffect(() => {
    const stop = new AbortController(), { signal } = stop
    let wasTab = false
    addEventListener('keydown', (event) => { wasTab = event.key === 'Tab' }, { signal, capture: true })
    addEventListener('pointerdown', () => { wasTab = false }, { signal, capture: true })
    // A click on the video gives it the keyboard, and Escape would no longer get here. Someone who goes there with Tab wants its buttons.
    addEventListener('blur', () => setTimeout(() => { if (!wasTab && !document.fullscreenElement && document.activeElement === frame.current) frame.current?.closest<HTMLElement>('.viewer')?.focus() }), { signal })
    addEventListener('message', (event) => {
      if (event.origin !== PLAYER || event.source !== frame.current?.contentWindow) return
      try { const state = JSON.parse(event.data).info?.playerState; if (state != null) isPlaying.current = state === 1 || state === 3 } catch { /* Not one of the player's own messages. */ }
    }, { signal })
    return () => stop.abort()
  }, [])
  const onKey = (event: KeyboardEvent) => {
    if (event.key === 'Escape') closeTrailer()
    else if (event.key === ' ') tell({ event: 'command', func: isPlaying.current ? 'pauseVideo' : 'playVideo', args: [] })
    else return false
    return true
  }
  return (
    <Viewer label="Trailer" class="trailer-viewer" onKey={onKey}>
      {id && (
        // YouTube only plays embeds that say which site they're on.
        <iframe ref={frame} title="Trailer" src={`${PLAYER}/embed/${id}?autoplay=1&rel=0&modestbranding=1&playsinline=1&enablejsapi=1&origin=${encodeURIComponent(location.origin)}`} referrerpolicy="strict-origin-when-cross-origin" allow="autoplay; encrypted-media; fullscreen" allowFullScreen onLoad={() => tell({ event: 'listening', id: 1, channel: 'widget' })} />
      )}
      <ViewerBar onBack={closeTrailer}><span class="space" /><TextOption title="Open in new tab" size={17} dim={0.85} onClick={leave} /></ViewerBar>
    </Viewer>
  )
}
