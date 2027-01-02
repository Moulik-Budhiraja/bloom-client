import { addAddress, alternatives, client, removeAddress, server } from '../state/accounts'
import { ask, show } from '../state/app'
import { IconButton, TextOption } from '../ui/pieces'
import { SettingsLine } from './settings-pieces'

export function ServerAddresses() {
  const owner = client.value
  if (!owner) return null
  const add = () => ask(`Another address for ${server.value.ServerName ?? 'this server'}`, 'Address', async (input) => {
    try {
      const base = await addAddress(owner, input), now = client.peek()
      if (base !== undefined && now?.accountKey === owner.accountKey) show(now.base === base ? 'Address added and in use now.' : 'Address added. The current address is still in use.')
    } catch (error) { if (client.peek() === owner) show((error as Error).message) }
  })
  return <SettingsLine title="Address"><div class="server-addresses">
    <span class="fact">{owner.base || location.origin}</span>
    {alternatives(owner).map((base) => <span class="alternate" key={base}>
      <span class="fact">{base || location.origin}</span>
      <IconButton icon="close" size={13} box={34} label={`Remove ${base || location.origin}`} onClick={() => { removeAddress(owner, base); show('Address removed') }} />
    </span>)}
    <TextOption title="Add another…" onClick={add} />
  </div></SettingsLine>
}
