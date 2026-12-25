import { useEffect, useMemo, useRef, useState } from 'preact/hooks'
import { addresses } from './clean'
import type { Files } from './files'
import { Zoomable } from './zoom'

const load = async (address: string | null) => {
  if (!address) return
  const image = new Image()
  image.src = address
  await image.decode().catch(() => {})
}

/** One page at a time. A click on its left half goes back, and one on the right goes on. */
export function ComicPages({ files, pages, place, onTurn }: { files: Files; pages: string[]; place: number; onTurn: (by: 1 | -1) => void }) {
  const book = useMemo(() => addresses(files), [files]), [shown, setShown] = useState<{ place: number; address: string | null; isLate: boolean } | null>(null), first = useRef(true)
  useEffect(() => book.forget, [book])
  useEffect(() => {
    let isOver = false
    const asked = performance.now()
    book.link(pages[place]).then(async (address) => {
      // The last page stays until this one is there. What has to be waited for fades in.
      await load(address)
      if (isOver) return
      setShown({ place, address, isLate: !first.current && performance.now() - asked > 60 })
      first.current = false
      book.keep([place - 1, place, place + 1].flatMap((one) => pages[one] ?? []))
      if (pages[place + 1]) await load(await book.link(pages[place + 1]))
    })
    return () => { isOver = true }
  }, [place, book])
  return (
    <div class="comic">
      <Zoomable page={String(shown?.place)} doubleTap={false} onTurn={onTurn} onTap={({ x }) => onTurn(x < 0 ? -1 : 1)}>
        {shown?.address && <img key={shown.place} class={`layer ${shown.isLate ? 'appears' : ''}`} src={shown.address} alt={`${shown.place + 1} of ${pages.length}`} draggable={false} />}
      </Zoomable>
    </div>
  )
}
