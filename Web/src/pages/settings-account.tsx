import { bytes } from '../api/format'
import { canSave, downloads, type Download } from '../state/downloads'
import { clearArtwork } from '../ui/picture'
import { ServerError } from '../api/client'
import { canSeal, client, current, server, setPasscode, signOut } from '../state/accounts'
import { ServerAddresses } from './server-addresses'
import { requestsEnabled, seerrAddress, seerrIssue, seerrUser, toggleSeerr } from '../state/seerr'
import { ask, go, show } from '../state/app'
import { thisDevice, version } from '../state/device'
import { FadingLine, TextOption } from '../ui/pieces'
import { SettingsBlock, SettingsLine } from './settings-pieces'

const Fact = ({ title, value = '' }: { title: string; value?: string }) => <SettingsLine title={title}><FadingLine><span class="fact">{value}</span></FadingLine></SettingsLine>

/** Incomplete transfers count in the list but only saved files contribute to the size. */
export function downloadSummary(entries: Pick<Download, 'account' | 'complete' | 'bytes'>[], account: string) {
  const saved = entries.filter((entry) => entry.account === account)
  const used = saved.reduce((total, entry) => total + (entry.complete ? entry.bytes : 0), 0)
  return saved.length ? `${saved.length} ${saved.length === 1 ? 'item' : 'items'}, ${bytes(used)}` : 'None'
}

export function AccountPart() {
  const account = current.value, hasPasscode = !!account?.sealed
  const owner = client.value, connected = !!seerrUser.value
  if (!account || !owner) return null
  const message = (text: string) => { if (owner === client.peek()) show(text) }
  const setCode = () => ask(`Passcode for ${account.userName}`, 'Passcode', async (code) => {
    if (owner !== client.peek()) return
    try { await setPasscode(code); message('Passcode set') } catch { message("The passcode couldn't be set.") }
  }, true)
  const removeCode = async () => { await setPasscode(null); message('Passcode removed') }
  const approve = () => ask('Code shown on the other device', '000000', async (code) => {
    if (owner !== client.peek()) return
    try { await owner.approveQuickConnect(code.replace(/\D/g, '')); message('The other device is signed in') } catch { message("That code didn't work.") }
  })
  const setPassword = () => {
    const from = client.peek()!, next = (old: string) => ask('Your new password', 'New password', (first) => ask('The new password once more', 'New password', async (second) => {
      if (from !== client.peek()) return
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
        <SettingsLine title="Seerr">
          <div class="server-addresses">
            {connected && <span class="fact">{seerrAddress.value}</span>}
            {!connected && requestsEnabled.value && <span class="fact">{seerrIssue.value || 'Connecting…'}</span>}
            {!connected && <TextOption title={requestsEnabled.value ? 'Try again' : 'Connect…'} onClick={() => toggleSeerr(true)} />}
            {requestsEnabled.value && <TextOption title="Disconnect" onClick={() => toggleSeerr(false)} />}
          </div>
        </SettingsLine>
        <SettingsLine title="Activity"><FadingLine>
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
      <SettingsBlock title={thisDevice}>
        {canSave() && <SettingsLine title="Downloads"><FadingLine>
          <TextOption title={downloadSummary(downloads.value, owner.accountKey)} isOn onClick={() => go({ page: 'downloads' })} />
        </FadingLine></SettingsLine>}
        <SettingsLine title="Saved artwork"><FadingLine>
          <TextOption title="Clear" onClick={() => { clearArtwork(owner.accountKey); message('Saved artwork cleared') }} />
        </FadingLine></SettingsLine>
        <Fact title="Bloom" value={version} />
      </SettingsBlock>
    </>
  )
}
