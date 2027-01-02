// Finding the server, and signing in with a code from a phone or with a password.
import { app, close, open, saveAccount, serverName, start, top, useAccount } from './app.js'
import { addresses, Client } from './api.js'
import { accounts, locations, newDevice } from './accounts.js'
import { accountKey, read, write } from './store.js'
import { Buttons, button, h, Page, put } from './ui.js'
import { HomePage, Input } from './pages.js'
import { ownAddress } from './tv.js'
export { chooseAccount, signInOrChoose } from './accountPages.js'

/** Looks for Jellyfin on every address next to the TV's own. Calls `found` for each one it hears from. */
export async function lookAround(ip, found, isWanted = () => true) {
  const net = /^(\d+\.\d+\.\d+)\.\d+$/.exec(ip || '')
  if (!net) return
  const left = Array.from({ length: 254 }, (x, i) => i + 1)
  const look = async () => {
    while (left.length && isWanted()) {
      const base = `http://${net[1]}.${left.shift()}:8096`
      try { const info = await new Client({ base }).info(1500); if (info && info.Id && isWanted()) found({ base, name: info.ServerName, version: info.Version, server: info.Id }) } catch (e) { /* Nobody there. */ }
    }
  }
  await Promise.all(Array.from({ length: 32 }, look))
}

/** Asks who's at an address someone typed. */
export async function findServer(typed) {
  for (const base of addresses(typed)) {
    try { const info = await new Client({ base }).info(5000); if (info && info.Id && info.Version) return { base, name: info.ServerName, version: info.Version, server: info.Id } } catch (e) { /* Then the next one. */ }
  }
  return null
}

function signedIn(server, answer, deviceId) {
  const account = Object.assign({}, server, { deviceId, token: answer.AccessToken, user: answer.User.Id, userName: answer.User.Name })
  const old = accounts().list.find((x) => accountKey(x) === accountKey(account))
  if (old) account.others = locations(old).filter((base) => base !== account.base)
  const finish = () => {
    if (!saveAccount(account)) return put(top().words || top().wrong, 'The TV couldn’t save your account.')
    write('server', server)
    start(new HomePage())
  }
  // A fresh Jellyfin sign-in is also the recovery route for a forgotten device passcode.
  if (old && old.lock) {
    const page = new Page('middle')
    page.scroll.appendChild(h('h1', '', 'Replace this sign-in?'))
    page.words = page.scroll.appendChild(h('p', '', `This removes the passcode for ${account.userName} on this TV.`))
    page.add(new Buttons([button('Cancel', close), button('Replace', finish)], 'big'))
    open(page)
  } else finish()
}

export class SignInPage extends Page {
  constructor() {
    super('middle')
    this.head = h('h1')
    this.words = h('p')
    this.code = h('div', 'code')
    this.scroll.appendChild(this.head)
    this.scroll.appendChild(this.words)
    this.scroll.appendChild(this.code)
    this.buttons = this.add(new Buttons([], 'big'))
  }
  shown() {
    this.isShown = true
    const server = read('server')
    if (this.server) this.ask(this.server); else if (server) this.ask(server); else this.look()
  }
  hidden() { this.isShown = false; this.round = null }

  look(autoSelect = true) {
    const round = this.round = {}, servers = []
    this.server = null
    put(this.head, 'Welcome to Bloom')
    put(this.words, 'Looking for your Jellyfin server')
    put(this.code)
    const draw = () => {
      this.buttons.set(servers.map((x) => button(x.name || x.base, () => this.ask(x))).concat(button('Enter an address', () => open(new AddressPage(this)))))
      if (this.isShown) this.focus(this.buttons)
    }
    draw()
    ownAddress().then((ip) => lookAround(ip, (server) => { servers.push(server); this.buttons.at = 0; put(this.words, 'Choose your server'); draw() }, () => this.round === round)).then(() => {
      if (this.round !== round) return
      if (autoSelect && servers.length === 1) this.ask(servers[0])
      else if (!servers.length) put(this.words, 'No server answered nearby')
    })
  }

  /** Shows a code until someone has approved it. */
  async ask(server) {
    const round = this.round = {}, isWanted = () => this.round === round, deviceId = newDevice(), client = new Client(Object.assign({ deviceId }, server))
    this.server = server
    useAccount(null)
    put(this.head, `Sign in to ${server.name || 'Jellyfin'}`)
    put(this.words, '\u00a0')
    put(this.code, '\u00a0')
    this.buttons.set([button('Use a password', () => open(new PasswordPage(server))), button('Change server', () => { this.buttons.at = 0; this.look(false) })])
    this.focus(this.buttons)
    while (isWanted()) {
      let quick
      try {
        const enabled = await client.quickConnectEnabled()
        if (!isWanted()) return
        if (!enabled) { put(this.words, 'Quick Connect is off on this server'); put(this.code); return }
        quick = await client.startQuickConnect()
      } catch (e) {
        if (!isWanted()) return
        put(this.words, `${server.name || 'The server'} isn’t answering. Trying again…`)
        put(this.code)
        await wait(4000)
        continue
      }
      if (!isWanted()) return
      put(this.words, 'Enter this code in Bloom or Jellyfin on another device, under Quick Connect.')
      put(this.code, `${quick.Code.slice(0, 3)} ${quick.Code.slice(3)}`)
      // The server forgets a code after ten minutes, and then there's a new one.
      for (let misses = 0; isWanted() && misses < 3;) {
        await wait(2000)
        if (!isWanted()) return
        try {
          const state = await client.quickConnect(quick.Secret)
          misses = 0
          if (!state.Authenticated || !isWanted()) continue
          const answer = await client.finishQuickConnect(quick.Secret)
          if (isWanted()) signedIn(server, answer, deviceId)
          return
        } catch (e) { misses += e.status ? 3 : 1 }
      }
    }
  }
}
const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms))

class AddressPage extends Page {
  constructor(parent) {
    super('middle')
    this.parent = parent
    this.wrong = h('p', 'wrong')
    this.scroll.appendChild(h('h1', '', 'Where is your server?'))
    this.input = this.add(new Input('192.168.1.20 or a web address', () => put(this.wrong), () => this.go()))
    this.input.el.type = 'url'
    this.scroll.appendChild(this.wrong)
    this.add(new Buttons([button('Connect', () => this.go())], 'big'))
  }
  async go() {
    put(this.wrong, 'Connecting')
    const server = await findServer(this.input.el.value)
    if (top() !== this) return
    if (!server) return put(this.wrong, 'There’s no Jellyfin server at that address')
    this.parent.server = server
    close()
  }
}

class PasswordPage extends Page {
  constructor(server) {
    super('middle')
    this.server = server
    this.wrong = h('p', 'wrong')
    this.scroll.appendChild(h('h1', '', `Sign in to ${server.name || 'Jellyfin'}`))
    this.name = this.add(new Input('Name', () => put(this.wrong), () => this.focus(this.password)))
    this.password = this.add(new Input('Password', () => put(this.wrong), () => { this.password.el.blur(); this.go() }))
    this.password.el.type = 'password'
    this.scroll.appendChild(this.wrong)
    this.add(new Buttons([button('Sign in', () => this.go())], 'big'))
  }
  async go() {
    if (this.busy) return
    this.busy = true
    const deviceId = newDevice()
    try {
      const answer = await new Client(Object.assign({ deviceId }, this.server)).signIn(this.name.el.value.trim(), this.password.el.value)
      if (top() === this) signedIn(this.server, answer, deviceId)
    } catch (e) { put(this.wrong, e.status === 401 ? 'That name and password don’t match' : e.message) }
    this.busy = false
  }
}
export { app, serverName }
