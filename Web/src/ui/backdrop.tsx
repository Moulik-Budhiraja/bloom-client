import { useEffect, useLayoutEffect, useRef, useState } from 'preact/hooks'
import type { Item } from '../api/types'
import { client } from '../state/accounts'
import { hasBrightArt } from '../state/app'
import { useIsActive } from '../state/pages'
import { behind, behindAtFirst, hashOf } from './art'
import { blurUrl } from './blurhash'
import { makeFrost, partAt, type Frost } from './frost'
import { metrics } from './metrics'
import { Picture, useArt } from './picture'

const made = new Map<string, Frost>()

/** Art that fills the window and stays where it is while the page scrolls over it. It loses its focus and goes under frost as the text comes up.
 *  Swiftfin's Apple TV app treats its backdrops the same way. `amount` is written into the page's style, so that scrolling draws nothing else again. */
export function Backdrop({ item, isCovered = false, isClear }: { item: Item; /** Covers all of the art from the start. */ isCovered?: boolean; /** Whether the art is still clear at the top. */ isClear: boolean }) {
  const owner = client.value, { width, height, isTall, margin } = metrics.value, isActive = useIsActive()
  const { url } = useArt(owner && behind(item, owner)), { url: first } = useArt(owner && behindAtFirst(item, owner)), [missing, setMissing] = useState<string | null>(null), [frost, setFrost] = useState<Frost | null>(() => (first && made.get(first)) || null)
  const has = !!url && url !== missing, hash = blurUrl(hashOf(item, 'wide'))
  useEffect(() => {
    if (!first) return
    const known = made.get(first)
    if (known) return setFrost(known)
    let isOver = false
    const image = new Image()
    image.crossOrigin = 'anonymous'
    image.src = first
    // Safari can say that a picture is ready before there's anything to draw. The second time it's true.
    image.decode().then(() => image.decode()).then(() => { const fresh = makeFrost(image); if (fresh) { made.set(first, fresh); if (made.size > 40) made.delete(made.keys().next().value!) } if (!isOver) setFrost(fresh) }, () => {})
    return () => { isOver = true }
  }, [first])
  const frame = { width, height: isTall ? height * 0.7 : height }, image = useRef<{ width: number; height: number }>({ width: 1920, height: 1080 })
  useLayoutEffect(() => {
    if (!isActive) return
    // The back arrow turns black on bright art.
    const spot = { x: margin - 12, y: 6, width: 40, height: 40 }
    hasBrightArt.value = has && isClear && !isCovered && !!frost && frost.brightness(partAt(spot, frame, image.current)) > 0.5
    return () => { hasBrightArt.value = false }
  }, [isActive, has, isClear, isCovered, frost, width, height])
  if (!has) return null
  return (
    <div class="backdrop" aria-hidden>
      {(frost?.url ?? hash) && <img class="layer frost" src={frost?.url ?? hash!} alt="" style={frost ? undefined : { filter: 'brightness(.42)' }} />}
      {!isCovered && <div class="clear"><div class="focus"><Picture url={url} first={first} hash={hashOf(item, 'wide')} isEager onFailure={() => setMissing(url)} onReady={(one) => { image.current = { width: one.naturalWidth, height: one.naturalHeight } }} /></div></div>}
    </div>
  )
}
