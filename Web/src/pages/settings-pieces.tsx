import type { ComponentChildren } from 'preact'
import { thisDevice } from '../state/device'
import { change, isLocal, setScope, settings, type Settings } from '../state/preferences'
import { MenuButton } from '../ui/bar'
import { Choices, FadingLine, PercentStepper, RowTitle } from '../ui/pieces'

function Scope({ title, setting }: { title: string; setting: string }) {
  const local = isLocal(setting), device = thisDevice === 'This computer' ? 'monitor' : 'phone'
  const label = `${title}: ${local ? 'This device' : 'All devices'}`
  return (
    <MenuButton icon={local ? device : 'cloud'} size={16} label={label} isOn={local} parts={() => [
      { entries: [
        { title: 'All devices', isOn: !local, run: () => setScope(setting, 'shared') },
        { title: 'This device', isOn: local, run: () => setScope(setting, 'local') },
      ] },
      ...(local ? [{ entries: [{ title: 'Use this value everywhere', run: () => setScope(setting, 'publish') }] }] : []),
    ]} />
  )
}

interface Row { title: string; setting?: string; children: ComponentChildren }

export const SettingsBlock = ({ title, setting, children }: Row) => (
  <section class="settings-block">
    {setting ? <div class="heading"><RowTitle text={title} /><Scope title={title} setting={setting} /></div> : <RowTitle text={title} />}
    {children}
  </section>
)

/** A label beside what can be chosen. On a phone it goes above the line, which then has the whole width. */
export const SettingsLine = ({ title, setting, children }: Row) => (
  <div class="setting"><div class="label">{title}{setting && <Scope title={title} setting={setting} />}</div>{children}</div>
)

type Plain = { [K in keyof Settings]: Settings[K] extends string | number | boolean ? K : never }[keyof Settings]
interface ChoiceProps<K extends Plain> { title: string; setting: K; options: readonly (readonly [Settings[K], string])[] }
export function Choice<K extends Plain>({ title, setting, options }: ChoiceProps<K>) {
  return <SettingsLine title={title} setting={setting}><Choices label={title} options={options} value={settings.value[setting]} onChange={(value) => change({ [setting]: value })} /></SettingsLine>
}
export const SWITCH = [[true, 'On'], [false, 'Off']] as const
type Switch = { [K in Plain]: Settings[K] extends boolean ? K : never }[Plain]
export const Toggle = ({ title, setting }: { title: string; setting: Switch }) => <Choice title={title} setting={setting} options={SWITCH} />

export function Percent({ title, ...rest }: { title: string } & Omit<Parameters<typeof PercentStepper>[0], 'name'>) {
  return <SettingsLine title={title} setting={rest.setting}><FadingLine><PercentStepper name={title} {...rest} /></FadingLine></SettingsLine>
}
