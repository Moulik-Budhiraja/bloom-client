// What photos, books and trailers have in common: they fill the window, take the keys, and fade away when they're closed.
import type { ComponentChildren } from 'preact'
import { useLayoutEffect, useRef } from 'preact/hooks'
import { IconButton } from '../ui/pieces'
import { takeKeys } from '../ui/keys'

interface ViewerProps { label: string; class?: string; onKey: (event: KeyboardEvent) => boolean; onMove?: (event: PointerEvent) => void; /** Told when one of its buttons gets the keyboard. */ onFocus?: () => void; children: ComponentChildren }
export function Viewer({ label, class: extra = '', onKey, onMove, onFocus, children }: ViewerProps) {
  const root = useRef<HTMLElement>(null), key = useRef(onKey)
  key.current = onKey
  useLayoutEffect(() => takeKeys((event) => key.current(event)), [])
  useLayoutEffect(() => {
    // A button that was clicked shouldn't light up again afterwards. One that was pressed with the keyboard should have it back.
    const element = root.current!, on = document.activeElement, before = on?.matches('button:not(:focus-visible), a:not(:focus-visible)') ? null : on
    element.focus({ preventScroll: true })
    return () => {
      // The page is already back under it by now, and what's left of the viewer fades away over it.
      queueMicrotask(() => {
        for (const frame of element.querySelectorAll('iframe')) frame.remove()
        element.inert = true
        element.classList.add('leaving')
        document.body.append(element)
      })
      setTimeout(() => element.remove(), 200)
      setTimeout(() => { if (before instanceof HTMLElement && before !== document.body && document.activeElement === document.body) before.focus({ preventScroll: true }) })
    }
  }, [])
  // A button that was clicked would keep the keyboard, and Space would press it again.
  const clicked = (event: MouseEvent) => { if (event.detail > 0 && document.activeElement?.matches('.viewer button')) root.current?.focus({ preventScroll: true }) }
  return <section ref={root} class={`viewer ${extra}`} role="dialog" aria-modal aria-label={label} tabIndex={-1} onClick={clicked} onPointerMove={onMove} onFocusCapture={(event) => { if (event.target !== event.currentTarget) onFocus?.() }}>{children}</section>
}

/** Gives the keyboard to what's being read, so that Up, Down and Space scroll it, unless someone is at one of the buttons with it. */
export const giveKeyboard = (to: { focus: (options?: FocusOptions) => void }) => { if (!document.activeElement?.matches('button:focus-visible')) to.focus({ preventScroll: true }) }

export function ViewerBar({ title, onBack, children }: { title?: string; onBack: () => void; children?: ComponentChildren }) {
  return <header class="viewer-bar"><IconButton icon="back" label="Back" size={26} onClick={onBack} />{title && <h1>{title}</h1>}{children}</header>
}
