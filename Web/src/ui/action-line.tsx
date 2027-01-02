import { useState } from 'preact/hooks'
import type { Item } from '../api/types'
import { actionsFor } from '../state/app'
import { useUnfolded } from './keys'
import { BackOption, FadingLine, IconButton, TextOption } from './pieces'

interface ActionLineProps { item: Item; /** What the page has a button for already. */ skips?: string[]; onPage?: boolean; /** For a button at the right edge, where there's only room before it. */ opensLeft?: boolean; size?: number; box?: number; textSize?: number; onOpen?: (isOpen: boolean) => void }
/** The More button. Its options run on as a line of text in the same row. */
export function ActionLine({ item, skips = [], onPage = false, opensLeft = false, size = 21, box = 48, textSize, onOpen }: ActionLineProps) {
  const [isOpen, setOpen] = useState(false), [submenu, setSubmenu] = useState<string | null>(null)
  const set = (now: boolean) => { setOpen(now); setSubmenu(null); onOpen?.(now) }
  useUnfolded(isOpen, () => set(false))
  const actions = isOpen ? actionsFor(item, { onPage }).filter((one) => !skips.includes(one.title)) : [], inside = actions.find((one) => one.title === submenu), dim = opensLeft ? 0.68 : 0.88
  const line = isOpen && (
    <FadingLine key={submenu ?? ''} class={`action-line ${opensLeft ? 'from-right' : ''}`}>
      {inside ? <><BackOption title={inside.title} size={textSize} onClick={() => setSubmenu(null)} />{inside.children?.map((child) => <TextOption key={child.title} title={child.title} size={textSize} dim={dim} onClick={() => { child.run?.(); set(false) }} />)}</>
        : actions.map((action) => <TextOption key={action.title} title={action.title} size={textSize} dim={dim} onClick={() => { if (action.children) setSubmenu(action.title); else { action.run?.(); set(false) } }} />)}
    </FadingLine>
  )
  return <>{opensLeft && line}<IconButton icon="more" label="More" size={size} box={box} isOn={isOpen} expanded={isOpen} onClick={() => set(!isOpen)} />{!opensLeft && line}</>
}
