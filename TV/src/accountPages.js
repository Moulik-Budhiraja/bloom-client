// Switching accounts never leaves the previous library or its remote controls underneath the picker.
import { app, open, saveAccount, start, top, useAccount, connect, disconnect, changed } from './app.js'
import { accounts, canLock, fastest, remember, selectedAccount, unlock } from './accounts.js'
import { HomePage, Input } from './pages.js'
import { SignInPage } from './signin.js'
import { Buttons, button, h, Page, put } from './ui.js'
import { accountKey } from './store.js'
import { refreshPreferences } from './preferences.js'
import * as art from './art.js'

class AccountList extends Page {
  constructor() {
    super('menu groups elsewhere')
    this.scroll.appendChild(h('h1', '', 'Accounts'))
    this.status = this.scroll.appendChild(h('p', 'quiet'))
    const { list, selected } = accounts()
    for (const account of list) {
      const name = h('span', '', account.userName, ' · ', account.name || account.base)
      const row = this.add(new Buttons([button(name, () => this.pick(account))]))
      if (accountKey(account) === selected) this.preferred = row
    }
    this.add(new Buttons([button('Add an account', () => open(new SignInPage()))]))
  }
  pick(account) {
    if (account.lock) {
      if (!canLock()) return put(this.status, 'Sign in again with Add an account to use this account on this TV.')
      open(new UnlockPage(account))
    } else enter(this, account)
  }
  hidden() { this.round = null; put(this.status) }
}

class UnlockPage extends Page {
  constructor(account) {
    super('middle')
    this.account = account
    this.scroll.appendChild(h('h1', '', account.userName))
    this.input = this.add(new Input('Passcode', () => put(this.status), () => this.go()))
    this.input.el.type = 'password'
    this.status = this.scroll.appendChild(h('p', 'wrong'))
    this.add(new Buttons([button('Unlock', () => this.go())], 'big'))
  }
  async go() {
    const passcode = this.input.el.value
    if (!passcode || this.round) return
    this.input.el.blur()
    this.input.el.value = ''
    const round = this.round = {}
    try {
      const account = await unlock(this.account, passcode)
      if (top() === this && this.round === round) enter(this, account)
    } catch (e) {
      if (top() !== this) return
      this.round = null
      put(this.status, 'That isn’t the passcode.')
      this.focus(this.input)
    }
  }
}

/** Don't open an account, even for background work, before it has been unlocked. */
async function enter(page, account) {
  const round = page.round = {}
  put(page.status, 'Connecting…')
  const current = () => top() === page && page.round === round
  const next = await fastest(account, current)
  if (!current()) return
  page.round = null
  if (!next) return put(page.status, 'No address answered for this account. Try again or sign in again.')
  if (!saveAccount(next.account, next.offline)) return put(page.status, 'The TV couldn’t save your account.')
  if (next.offline) retryAddress(app.client)
  start(new HomePage())
}

export const signInOrChoose = () => accounts().list.length ? new AccountList() : new SignInPage()

export function chooseAccount() {
  useAccount(null)
  start(signInOrChoose())
}

export function resumeAccount() {
  const selected = selectedAccount()
  if (selected && selected.token && !selected.lock && !selected.server) {
    useAccount(selected)
    start(new HomePage())
  } else {
    const page = signInOrChoose()
    start(page)
    if (selected) page.pick(selected)
  }
}

/** When the server comes back without a change of network, recheck its identity before retrying. */
function retryAddress(client) {
  clearTimeout(client.retryAddress)
  client.retryDelay = Math.min(30000, client.retryDelay ? client.retryDelay * 2 : 2000)
  client.retryAddress = setTimeout(() => {
    if (client === app.client && !document.hidden) refreshAddress()
  }, client.retryDelay)
}

/** On a new network even the last known address may belong to a different server.
 * Pause authenticated work before polling and resume it only after verification. */
export async function refreshAddress(waking = false) {
  const { account, client } = app
  if (!client) return
  if (document.hidden) { client.offline = true; return }
  clearTimeout(client.retryAddress)
  if (waking && app.player && app.player.offline) app.player.wake()
  else if (waking && app.player) client.waking = app.player
  const round = client.verifying = {}
  const current = () => client === app.client && client.verifying === round
  // A stream already open has the old address in its URL. Verify that same address before resuming it.
  const streaming = (app.player && !app.player.offline) || (app.listener && !app.listener.offline) || app.sync.isActive
  const next = await fastest(account, () => current() && account === app.account && !document.hidden, streaming)
  if (!current()) return
  client.verifying = null
  if (document.hidden) { client.offline = true; return }
  if (account !== app.account) return refreshAddress(waking)
  const wasOffline = client.offline
  client.offline = !next || !!next.offline
  if (client.offline) {
    disconnect()
    if (next) retryAddress(client)
    else chooseAccount()
    return
  }
  client.retryDelay = 0
  const moved = next.account.base !== account.base
  if (moved) {
    disconnect()
    app.account = next.account
    remember(app.account)
    client.base = app.account.base
    changed()
    art.useClient(client)
  }
  refreshPreferences()
  connect()
  if (waking || moved || wasOffline || client.waking) {
    if (app.player && client.waking === app.player) app.player.wake()
    else if (!app.player && top() && top().shown) top().shown(false)
    client.waking = null
    if (app.sync) app.sync.wake()
  }
}
