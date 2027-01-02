import { useLayoutEffect, useRef } from 'preact/hooks'
import { enlarged, shrink } from '../state/enlarged'
import { Picture } from '../ui/picture'
import { Viewer } from './frame'
import { Zoomable } from './zoom'

/** A cover, portrait or album sleeve, with the same zoom and pan as a photograph. */
export function Enlarged() {
  const { title, preview, original, spot } = enlarged.value!, picture = useRef<HTMLDivElement>(null)
  useLayoutEffect(() => {
    if (matchMedia('(prefers-reduced-motion: reduce)').matches) return
    const element = picture.current!
    const home = () => {
      const box = spot.getBoundingClientRect()
      if (!box.width || !box.height || box.bottom < 0 || box.top > innerHeight) return
      const x = box.left + box.width / 2 - innerWidth / 2, y = box.top + box.height / 2 - innerHeight / 2
      return { transform: `translate(${x}px, ${y}px) scale(${Math.max(box.width / innerWidth, box.height / innerHeight)})` }
    }
    const from = home()
    if (from) element.animate([from, { transform: 'none' }], { duration: 300, easing: 'ease-out' })
    return () => {
      const to = home()
      if (to) element.animate([{ transform: 'none' }, to], { duration: 200, easing: 'ease-in' })
    }
  }, [spot])
  return (
    <Viewer class="photo-viewer" label={title} onKey={(event) => { if (event.key !== 'Escape') return false; shrink(); return true }}>
      <Zoomable page={preview} onTurn={(by) => { if (by < 0) shrink() }} onDismiss={shrink} onTap={shrink}>
        <div class="fill" ref={picture} style={{ cursor: 'zoom-out' }}><Picture url={original} first={preview} fit="contain" isEager /></div>
      </Zoomable>
    </Viewer>
  )
}
