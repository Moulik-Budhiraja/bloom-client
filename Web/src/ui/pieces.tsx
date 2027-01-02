import type { ComponentChildren, JSX } from 'preact'
import { useEffect, useLayoutEffect, useRef, useState } from 'preact/hooks'
import { Client } from '../api/client'
import type { User } from '../api/types'
import { client } from '../state/accounts'
import { settings, change, usual, type Settings } from '../state/preferences'
import { Icon, type IconName } from './icons'
import { metrics } from './metrics'
import { Picture } from './picture'

interface PointerHooks { onPointerEnter?: (event: PointerEvent) => void; onPointerLeave?: (event: PointerEvent) => void; onPointerDown?: (event: PointerEvent) => void }
interface IconButtonProps extends PointerHooks { icon: IconName; label: string; size?: number; box?: number; isOn?: boolean; isDisabled?: boolean; seconds?: number; class?: string; expanded?: boolean; hasMenu?: boolean; onClick: (event: JSX.TargetedMouseEvent<HTMLButtonElement>) => void }
export function IconButton({ icon, label, size = 23, box = 40, isOn = false, isDisabled = false, seconds, class: extra = '', expanded, hasMenu, onPointerEnter, onPointerLeave, onPointerDown, onClick }: IconButtonProps) {
  return (
    <button type="button" class={`icon-button ${isOn ? 'on' : ''} ${extra}`} style={{ width: box, height: box }} title={label} aria-label={label} aria-pressed={isOn || undefined} aria-expanded={expanded} aria-haspopup={hasMenu ? 'menu' : undefined} disabled={isDisabled} onPointerEnter={onPointerEnter} onPointerLeave={onPointerLeave} onPointerDown={onPointerDown} onClick={onClick}>
      <Icon name={icon} size={size} seconds={seconds} />
    </button>
  )
}

/** The one solid button: the main thing to do on a page. */
export function SolidButton({ title, icon, isDisabled = false, isWide = false, type = 'button', onPointerEnter, onPointerLeave, onPointerDown, onClick }: { title: string; icon?: IconName; isDisabled?: boolean; isWide?: boolean; type?: 'button' | 'submit'; onClick?: () => void } & PointerHooks) {
  return <button type={type} class={`solid ${isWide ? 'full' : ''} ${icon ? 'has-icon' : ''}`} disabled={isDisabled} onPointerEnter={onPointerEnter} onPointerLeave={onPointerLeave} onPointerDown={onPointerDown} onClick={onClick}>{icon && <Icon name={icon} />}<span>{title}</span></button>
}

interface TextOptionProps extends PointerHooks { title: string; isOn?: boolean; size?: number; dim?: number; padding?: number; isDisabled?: boolean; role?: 'tab' | 'radio'; label?: string; onClick: (event: JSX.TargetedMouseEvent<HTMLButtonElement>) => void }
/** A choice written as text. Chosen ones are brighter and heavier; nothing is boxed. The heavier copy holds the width, so choosing something doesn't move its neighbours. */
export function TextOption({ title, isOn = false, size, dim = 0.68, padding = 11, isDisabled = false, role, label, onPointerEnter, onPointerLeave, onPointerDown, onClick }: TextOptionProps) {
  const chosen = role === 'tab' ? { 'aria-selected': isOn } : role === 'radio' ? { 'aria-checked': isOn } : {}
  return (
    <button type="button" class={`option ${isOn ? 'on' : ''}`} data-text={title} role={role} {...chosen} aria-label={label} disabled={isDisabled} style={{ fontSize: size, paddingInline: padding, '--dim': dim }} onPointerEnter={onPointerEnter} onPointerLeave={onPointerLeave} onPointerDown={onPointerDown} onClick={onClick}><span>{title}</span></button>
  )
}
/** Leads back out of a line of options that opened from another. */
export const BackOption = ({ title, size, onClick }: { title: string; size?: number; onClick: () => void }) => <button type="button" class="option back" style={{ fontSize: size }} onClick={onClick}><Icon name="back" size={16} /><span>{title}</span></button>

/** Keeps doing something for as long as a button is held. */
function useRepeat(run: () => void) {
  const latest = useRef(run), timer = useRef(0)
  latest.current = run
  const stop = () => { clearTimeout(timer.current) }
  useEffect(() => stop, [])
  return {
    onPointerDown: () => { const again = (ms: number) => { timer.current = window.setTimeout(() => { latest.current(); again(90) }, ms) }; again(420) },
    onPointerUp: stop, onPointerLeave: stop, onPointerCancel: stop,
  }
}

interface StepperProps { name: string; text: string; less?: string; more?: string; canLess?: boolean; canMore?: boolean; isUsual: boolean; onStep: (direction: 1 | -1) => void; onReset: () => void }
/** A number between a minus and a plus. Reset is always there, so that the plus doesn't move from under the pointer after its first click. */
export function StepperLine({ name, text, less = 'smaller', more = 'larger', canLess = true, canMore = true, isUsual, onStep, onReset }: StepperProps) {
  const down = useRepeat(() => { if (canLess) onStep(-1) }), up = useRepeat(() => { if (canMore) onStep(1) })
  return (
    <div class="stepper" role="group" aria-label={name}>
      <button type="button" class="icon-button" aria-label={`${name} ${less}`} title={less[0].toUpperCase() + less.slice(1)} disabled={!canLess} {...down} onClick={() => onStep(-1)}><Icon name="minus" size={21} /></button>
      <output>{text}</output>
      <button type="button" class="icon-button" aria-label={`${name} ${more}`} title={more[0].toUpperCase() + more.slice(1)} disabled={!canMore} {...up} onClick={() => onStep(1)}><Icon name="plus" size={21} /></button>
      <span class={isUsual ? 'absent' : ''}><TextOption title="Reset" isDisabled={isUsual} onClick={onReset} /></span>
    </div>
  )
}
type NumberSetting = { [K in keyof Settings]: Settings[K] extends number ? K : never }[keyof Settings]
/** Steps through the percentages of a setting. */
export function PercentStepper({ name, setting, range: [low, high], by, less, more }: { name: string; setting: NumberSetting; range: readonly [number, number]; by: number; less?: string; more?: string }) {
  const value = settings.value[setting]
  return (
    <StepperLine
      name={name} text={`${Math.round(value)}%`} less={less} more={more} canLess={value > low} canMore={value < high} isUsual={value === usual[setting]} onReset={() => change({ [setting]: usual[setting] })}
      onStep={(direction) => {
        // Lands on whole steps, wherever an older choice left it.
        const now = settings.peek()[setting], next = direction > 0 ? (Math.floor(now / by) + 1) * by : (Math.ceil(now / by) - 1) * by
        change({ [setting]: Math.min(high, Math.max(low, next)) })
      }}
    />
  )
}

/** One line that scrolls sideways when it's too long, and fades at whichever end has more. `at` is brought into view. */
export function FadingLine({ children, at, class: extra = '', role, label }: { children: ComponentChildren; at?: string | number | null; class?: string; role?: 'tablist' | 'radiogroup'; label?: string }) {
  const line = useRef<HTMLDivElement>(null), isFirst = useRef(true), faded = useRef([false, false])
  const look = () => {
    const element = line.current
    if (!element) return
    // Every change has the browser measure the page again, and a page has several of these.
    const next = [element.scrollLeft > 2, element.scrollLeft + element.clientWidth < element.scrollWidth - 2]
    ;['--left', '--right'].forEach((name, i) => { if (next[i] !== faded.current[i]) element.style.setProperty(name, next[i] ? '0' : '1') })
    faded.current = next
  }
  useLayoutEffect(() => {
    const watcher = new ResizeObserver(look)
    watcher.observe(line.current!)
    if (line.current!.firstElementChild) watcher.observe(line.current!.firstElementChild)
    return () => watcher.disconnect()
  }, [])
  useLayoutEffect(() => {
    const element = line.current!, chosen = element.querySelector<HTMLElement>('.on')
    if (at != null && chosen) element.scrollTo({ left: chosen.offsetLeft - (element.clientWidth - chosen.offsetWidth) / 2, behavior: isFirst.current ? 'instant' : 'smooth' })
    isFirst.current = false
  }, [at, metrics.value.width])
  return <div class={`fading ${extra}`} ref={line} onScroll={look} role={role} aria-label={label}><div class="inside">{children}</div></div>
}

/** The parts of a page, or a few choices of which one holds. */
export function Choices<T extends string | number | boolean | null>({ options, value, onChange, size, dim, isTabs = false, label }: { options: readonly (readonly [T, string])[]; value: T; onChange: (value: T) => void; size?: number; dim?: number; isTabs?: boolean; label?: string }) {
  return (
    <FadingLine at={String(value)} role={isTabs ? 'tablist' : 'radiogroup'} label={label}>
      {options.map(([one, title]) => <TextOption key={String(one)} title={title} isOn={one === value} size={size} dim={dim} role={isTabs ? 'tab' : 'radio'} onClick={() => onChange(one)} />)}
    </FadingLine>
  )
}

/** A label beside its line of options. On a phone it goes above the line, which then has the whole width. */
export const LabelledRow = ({ title, children }: { title: string; children: ComponentChildren }) => <><div class="label">{title}</div><div class="content">{children}</div></>
export const Lines = ({ children, class: extra = '' }: { children: ComponentChildren; class?: string }) => <div class={`lines ${extra}`}>{children}</div>

export const Spinner = ({ size = 26 }: { size?: number }) => <svg class="spinner" width={size} height={size} viewBox="0 0 26 26" role="img" aria-label="Loading"><circle cx="13" cy="13" r="11.5" pathLength="100" /></svg>

export const RowTitle = ({ text }: { text: string }) => <h2 class="row-title">{text}</h2>
export const PageTitle = ({ text }: { text: string }) => <h1 class="page-title">{text}</h1>

/** Says that there's nothing here, or that something went wrong and what to do. */
export const EmptyMessage = ({ text, button, onClick }: { text: string; button?: string; onClick?: () => void }) => <div class="empty"><p>{text}</p>{button && <SolidButton title={button} onClick={onClick} />}</div>

/** The same muted colour for the same name every time. */
const COLORS = ['#b5664a', '#547a6b', '#596b99', '#8c6185', '#998047']
const colorOf = (name: string) => COLORS[[...name].reduce((sum, one) => (sum * 31 + one.codePointAt(0)!) & 0xffff, 0) % COLORS.length]
export function Avatar({ name, user, size, from }: { from?: Client; name: string; user?: User | null; size: number }) {
  const url = user ? (from ?? client.value ?? new Client()).userImageUrl(user) : null
  return <span class="avatar" style={{ width: size, height: size, background: colorOf(name), fontSize: size * 0.46 }}>{[...name][0]?.toUpperCase()}{url && <Picture url={url} isEager />}</span>
}

/** A field that's written straight on the page. */
interface FieldProps { value: string; onInput: (text: string) => void; placeholder: string; isSecret?: boolean; name?: string; complete?: string; isFocused?: boolean; class?: string; onKeyDown?: (event: JSX.TargetedKeyboardEvent<HTMLInputElement>) => void; type?: string; reference?: { current: HTMLInputElement | null } }
export function Field({ value, onInput, placeholder, isSecret, name, complete, isFocused, class: extra = '', onKeyDown, type, reference }: FieldProps) {
  const own = useRef<HTMLInputElement>(null), input = reference ?? own
  useEffect(() => { if (isFocused) input.current?.focus({ preventScroll: true }) }, [isFocused])
  return <input ref={input} class={`field ${extra}`} type={type ?? (isSecret ? 'password' : 'text')} value={value} name={name} placeholder={placeholder} aria-label={placeholder} autocomplete={complete ?? 'off'} autocapitalize="off" autocorrect="off" spellcheck={false} onInput={(event) => onInput(event.currentTarget.value)} onKeyDown={onKeyDown} />
}

/** For what should go away once it has faded out: whether it's still there, and whether it's on. */
export function usePresence(isOn: boolean, ms = 220): { isThere: boolean; isShown: boolean } {
  const [isThere, setThere] = useState(isOn), [isShown, setShown] = useState(false)
  useEffect(() => {
    if (isOn) { setThere(true); const frame = requestAnimationFrame(() => requestAnimationFrame(() => setShown(true))); return () => cancelAnimationFrame(frame) }
    setShown(false)
    const timer = setTimeout(() => setThere(false), ms)
    return () => clearTimeout(timer)
  }, [isOn])
  return { isThere: isThere || isOn, isShown: isShown && isOn }
}
