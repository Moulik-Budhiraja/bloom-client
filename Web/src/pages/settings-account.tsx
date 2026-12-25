import { canSeal, client, current, server, setPasscode, signOut } from '../state/accounts'
import { ask, show } from '../state/app'
import { thisDevice, version } from '../state/device'
import { FadingLine, TextOption } from '../ui/pieces'
import { SettingsBlock, SettingsLine } from './settings-pieces'

const Fact = ({ title, value = '' }: { title: string; value?: string }) => <SettingsLine title={title}><FadingLine><span class="fact">{value}</span></FadingLine></SettingsLine>

export function AccountPart() {
  const account = current.value, hasPasscode = !!account?.sealed
  if (!account) return null
  const setCode = () => ask(`Passcode for ${account.userName}`, 'Passcode', async (code) => {
    try { await setPasscode(code); show('Passcode set') } catch { show("The passcode couldn't be set.") }
  }, true)
  const removeCode = async () => { await setPasscode(null); show('Passcode removed') }
  const approve = () => ask('Code shown on the other device', '000000', async (code) => {
    try { await client.peek()!.approveQuickConnect(code.replace(/\D/g, '')); show('The other device is signed in') } catch { show("That code didn't work.") }
  })
  return (
    <>
      <SettingsBlock title="Server">
        <Fact title="Name" value={server.value.ServerName} />
        <Fact title="Version" value={server.value.Version} />
        <Fact title="Address" value={location.origin} />
      </SettingsBlock>
      <SettingsBlock title="You">
        <Fact title="Signed in as" value={account.userName} />
        {(hasPasscode || canSeal()) && (
          <SettingsLine title="Passcode">
            <FadingLine>
              {hasPasscode && <TextOption title="Remove the passcode" onClick={removeCode} />}
              {canSeal() && <TextOption title={hasPasscode ? 'Change it…' : 'Set a passcode…'} onClick={setCode} />}
            </FadingLine>
          </SettingsLine>
        )}
        <SettingsLine title="Quick Connect"><FadingLine><TextOption title="Sign in another device…" onClick={approve} /></FadingLine></SettingsLine>
        <SettingsLine title=""><FadingLine><TextOption title="Sign out" onClick={() => signOut(account)} /></FadingLine></SettingsLine>
      </SettingsBlock>
      <SettingsBlock title={thisDevice}><Fact title="Bloom" value={version} /></SettingsBlock>
    </>
  )
}
