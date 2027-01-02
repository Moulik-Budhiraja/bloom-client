import { ServerError } from '../api/client'
import { canSeal, client, current, server, setPasscode, signOut } from '../state/accounts'
import { ServerAddresses } from './server-addresses'
import { connectSeerr, requestsEnabled, seerrIssue, seerrUser, toggleSeerr } from '../state/seerr'
import { ask, go, show } from '../state/app'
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
  const setPassword = () => {
    const from = client.peek()!, next = (old: string) => ask('Your new password', 'New password', (first) => ask('The new password once more', 'New password', async (second) => {
      if (first !== second) return show("Those weren't the same, so your password hasn't changed.")
      try { await from.changePassword(old, first); show('Password changed. Your other devices have to sign in again.', [], 5) } catch (error) { show(error instanceof ServerError && error.status === 403 ? "Your current password wasn't right." : "The password couldn't be changed.") }
    }, true), true)
    // Servers don't always say that there's none yet.
    ask('Your current password', 'Current password', next, true, true)
  }
  return (
    <>
      <SettingsBlock title="Server">
        <Fact title="Name" value={server.value.ServerName} />
        <Fact title="Version" value={server.value.Version} />
        <ServerAddresses />
        <SettingsLine title="Requests">
          <FadingLine>
            <TextOption title="On" isOn={requestsEnabled.value} onClick={() => toggleSeerr(true)} />
            <TextOption title="Off" isOn={!requestsEnabled.value} onClick={() => toggleSeerr(false)} />
            {requestsEnabled.value && !seerrUser.value && <TextOption title="Try again" onClick={() => connectSeerr(true)} />}
          </FadingLine>
        </SettingsLine>
        {requestsEnabled.value && !seerrUser.value && seerrIssue.value && <SettingsLine title="Seerr"><span class="fact connection-issue">{seerrIssue.value}</span></SettingsLine>}
        <SettingsLine title=""><FadingLine>
          <TextOption title="Server downloads" onClick={() => go({ page: 'transfers' })} />
          <TextOption title="Your taste" onClick={() => go({ page: 'taste' })} />
        </FadingLine></SettingsLine>
      </SettingsBlock>
      <SettingsBlock title="You">
        <Fact title="Signed in as" value={account.userName} />
        <SettingsLine title="Password"><FadingLine><TextOption title="Change it…" onClick={setPassword} /></FadingLine></SettingsLine>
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
