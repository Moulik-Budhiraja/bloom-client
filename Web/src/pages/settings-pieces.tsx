import type { ComponentChildren } from 'preact'
import { change, settings, type Settings } from '../state/preferences'
import { Choices, FadingLine, PercentStepper, RowTitle } from '../ui/pieces'

export const SettingsBlock = ({ title, children }: { title: string; children: ComponentChildren }) => <section class="settings-block"><RowTitle text={title} />{children}</section>

/** A label beside what can be chosen. On a phone it goes above the line, which then has the whole width. */
export const SettingsLine = ({ title, children }: { title: string; children: ComponentChildren }) => <div class="setting"><div class="label">{title}</div>{children}</div>

type Plain = { [K in keyof Settings]: Settings[K] extends string | number | boolean ? K : never }[keyof Settings]
interface ChoiceProps<K extends Plain> { title: string; setting: K; options: readonly (readonly [Settings[K], string])[] }
/** One of the settings that this browser keeps. */
export function Choice<K extends Plain>({ title, setting, options }: ChoiceProps<K>) {
  return <SettingsLine title={title}><Choices label={title} options={options} value={settings.value[setting]} onChange={(value) => change({ [setting]: value })} /></SettingsLine>
}
export const SWITCH = [[true, 'On'], [false, 'Off']] as const
type Switch = { [K in Plain]: Settings[K] extends boolean ? K : never }[Plain]
export const Toggle = ({ title, setting }: { title: string; setting: Switch }) => <Choice title={title} setting={setting} options={SWITCH} />

export function Percent({ title, ...rest }: { title: string } & Omit<Parameters<typeof PercentStepper>[0], 'name'>) {
  return <SettingsLine title={title}><FadingLine><PercentStepper name={title} {...rest} /></FadingLine></SettingsLine>
}
