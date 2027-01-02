import type { ComponentChildren, JSX } from 'preact'
import { enlarge } from '../state/enlarged'

export function Enlargeable({ title, children, class: classes = 'picture', style, hasPicture = true }: {
  title: string; children: ComponentChildren; class?: string; style?: JSX.CSSProperties; hasPicture?: boolean
}) {
  if (!hasPicture) return <span class={classes} style={style}>{children}</span>
  return <button type="button" class={classes} style={{ ...style, cursor: 'zoom-in' }} aria-label={`Enlarge ${title}`} onClick={(event) => enlarge(title, event.currentTarget)}>{children}</button>
}
