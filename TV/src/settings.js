// Settings: the same ones as on the other devices, under the same names. Each can be for all devices, or only for this TV.
import { app, close, open, serverName, signOut, start, swap } from './app.js'
import { arrive, depart, move } from './motion.js'
import { subtitleStyle } from './look.js'
import { FONTS, HOME_SECTIONS, isLocal, MODES, prefs, ranges, rateName, RATES, refreshPreferences, refused, SEGMENTS, setLocal, setPref, step, usual } from './preferences.js'
import * as text from './text.js'
import { Buttons, button, h, icon, Message, Page } from './ui.js'
import { Input, watchable } from './pages.js'
import { chooseAccount, findServer, signInOrChoose } from './signin.js'
import { useClient } from './art.js'
import { remove } from './store.js'
import { refreshAddress } from './accountPages.js'
import { canLock, checkAddress, locations, remember, seal } from './accounts.js'
import { isWrappedSeason, watchWrappedSeason } from './wrapped/season.js'

const SWITCH = [[true, 'On'], [false, 'Off']]
const seconds = (...all) => all.map((x) => [x, `${x} s`])
const ACTIONS = [['ask', 'Show button'], ['skip', 'Skip'], ['ignore', 'Play']]
const COLOURS = [['#FFFFFF', 'White'], ['#F2E7C9', 'Cream'], ['#FFE34D', 'Yellow'], ['#C8C8C8', 'Gray']]

/** Where there are more choices, those at the edge fade out over this much. What's chosen may be a little way into it, but what has focus may not. */
const FADE = 110, SLACK = 26
/** One line: the name of a setting, what there is to choose, and at the end whether that's for all devices or only for this TV. */
class Setting extends Buttons {
  /** `make` gives what's in the line now, each with a name of its own. */
  constructor(label, key, make) {
    super([], 'setting', label)
    this.make = make
    if (key) {
      this.key_ = key
      // Keeping what's set already changes nothing else that would be heard of.
      this.apart = button('', () => { setLocal(key, !isLocal(key)); this.page.update() })
      this.apart.el.classList.add('scope')
      this.el.appendChild(this.apart.el)
    }
    this.update()
  }
  /** Only a line that has other things in it than before is drawn again. */
  update() {
    const list = this.make(), names = JSON.stringify(list.map((x) => [x.name, !!x.isLabel])), isScope = this.apart && this.list[this.at] === this.apart, was = this.drawn && this.list[this.at]
    if (this.drawn !== names) {
      this.drawn = names
      const all = list.filter((x) => !x.isLabel), at = was ? all.findIndex((x) => x.name === was.name) : all.findIndex((x) => x.isOn && x.isOn())
      // An arrow that can't go on gives way to the other one, and Reset to what's next to it.
      this.at = isScope ? all.length : Math.max(0, at < 0 && was ? Math.min(this.at, all.length - 1) : at)
      this.set(list)
    }
    this.refresh()
    if (!this.apart) return
    const isOwn = isLocal(this.key_)
    this.apart.el.textContent = isOwn ? 'This TV' : 'All devices'
    this.apart.el.classList.toggle('local', isOwn)
  }
  refresh() { super.refresh(); if (this.say) this.say() }
  get isApart() { return !!this.apart && this.list[this.at] === this.apart }
  /** Going down along the ends of the lines stays there. Otherwise it goes to what's chosen. */
  focus(x) {
    if (x != null && !this.hasFocus) {
      const isApart = x === Infinity && this.apart, rest = this.list.filter((b) => b !== this.apart), on = rest.findIndex((b) => b.isOn && b.isOn())
      this.at = isApart ? this.list.length - 1 : on >= 0 ? on : this.nearest(rest, x)
    }
    super.focus()
  }
  bring(one) { if (one !== this.apart) this.place(this.measure(one)) }
  /** How far the choices have to move for one of them to be in sight, by itself what's chosen, and on which sides there are more. */
  measure(focused) {
    const one = focused || this.list.find((b) => b.isOn && b.isOn()) || this.list[0], room = focused ? FADE : FADE - SLACK
    const width = this.strip.parentNode.offsetWidth, { offsetLeft: from, offsetWidth: size } = one.el, over = Math.max(0, this.end.offsetLeft + this.end.offsetWidth - width)
    const shift = one === this.list[0] ? 0 : Math.min(over, Math.max(0, Math.min(from - room, Math.max(this.shift || 0, from + size + room - width))))
    return { shift, isCut: shift > 0, isMore: shift < over }
  }
  place({ shift, isCut, isMore }) {
    if (shift !== (this.shift || 0)) move(this.strip, -shift, 0)
    this.shift = shift
    this.el.classList.toggle('cut', isCut)
    this.el.classList.toggle('more', isMore)
  }
}
const named = (name, one) => Object.assign(one, { name })
const valueOf = (key) => (prefs[key] === undefined ? false : prefs[key])
const choice = (label, key, options) => new Setting(label, key, () => (typeof options === 'function' ? options() : options).map(([value, name]) => named(name, button(name, () => { if (valueOf(key) !== value) setPref(key, value) }, () => valueOf(key) === value))))
/** A share that goes up and down in steps. */
function percent(label, key) {
  const [least, most] = ranges[key], value = h('div', 'value'), by = (name, way) => named(name, { el: h('div', 'button round', icon(name)), run: () => setPref(key, step(key, way)) })
  const minus = by('minus', -1), plus = by('plus', 1), again = named('again', button('Reset', () => setPref(key, usual[key])))
  const line = new Setting(label, key, () => {
    value.textContent = `${Math.round(prefs[key])}%`
    minus.el.classList.toggle('dim', prefs[key] <= least)
    plus.el.classList.toggle('dim', prefs[key] >= most)
    return [minus, { el: value, isLabel: true }, plus].concat(prefs[key] === usual[key] ? [] : again)
  })
  line.el.classList.add('steps')
  return line
}
const language = (label, key) => choice(label, key, () => { const now = prefs[key]; return text.LANGUAGES.concat(text.LANGUAGES.some((x) => x[0] === now) ? [] : [[now, text.languageName(now)]]) })
const action = (label, name, run) => new Setting(label, null, () => [named(name, button(name, run))])
const fact = (label, words) => ({ isFact: true, el: h('div', 'buttons setting', h('span', 'label', label), h('div', 'fact', words || '')) })

/** A row of the home page: whether it's there, and where. */
function homeRow(page, id) {
  const shown = () => prefs.homeSections
  const turn = (is) => () => { if (shown().includes(id) !== is) setPref('homeSections', is ? shown().concat(id) : shown().filter((x) => x !== id)) }
  const go = (way) => () => {
    const other = shown()[shown().indexOf(id) + way]
    if (other) setPref('homeSections', shown().map((x) => (x === id ? other : x === other ? id : x)))
  }
  const arrow = (name, way) => named(name, { el: h('div', 'button round', icon(name)), run: go(way) })
  const line = new Setting(HOME_SECTIONS[id], 'homeSections', () => {
    const at = shown().indexOf(id), list = [named('On', button('On', turn(true), () => shown().includes(id))), named('Off', button('Off', turn(false), () => !shown().includes(id)))]
    if (at < 0) return list
    const up = arrow('up', -1), down = arrow('down', 1)
    up.isLabel = at === 0
    down.isLabel = at === shown().length - 1
    for (const one of [up, down]) one.el.classList.toggle('dim', !!one.isLabel)
    return list.concat(up, down)
  })
  line.section = id
  return line
}
const homeOrder = () => prefs.homeSections.concat(Object.keys(HOME_SECTIONS).filter((x) => !prefs.homeSections.includes(x)))

/** Tells how fast the server gets here. */
function speedTest(page) {
  let speed = null, isTesting = false
  const words = () => (isTesting ? 'Testing…' : speed == null ? 'Test the speed' : `${Math.floor(speed)} Mbps, test again`)
  const one = named('test', button(words(), async () => {
    if (isTesting) return
    isTesting = true
    line.refresh()
    try { speed = await app.client.measureSpeed(20000000) } catch (e) { page.say('The server didn’t answer the test.') }
    isTesting = false
    line.refresh()
  }, () => speed != null)), line = new Setting('Connection', null, () => [one])
  line.say = () => { one.el.textContent = words() }
  return line
}

/** What's on each tab: headings, and the lines under them. */
const TABS = {
  Playback: (page) => [
    'Quality',
    choice('At home', 'homeBitrate', RATES.map((x) => [x, rateName(x)])),
    choice('Away from home', 'awayBitrate', RATES.map((x) => [x, rateName(x)])),
    choice('Largest picture', 'maxHeight', [[0, 'Any'], [2160, '4K'], [1080, '1080p'], [720, '720p']]),
    speedTest(page),
    'Picture',
    choice('HDR', 'hdr', [['automatic', 'Automatic'], ['off', 'Off']]),
    'While watching',
    choice('Play the next episode', 'playNext', SWITCH),
    choice('Ask if you’re still watching', 'stillWatchingAfter', [[0, 'Never'], [2, 'After 2 episodes'], [3, '3'], [5, '5']]),
    choice('Skip back', 'skipBack', seconds(5, 10, 15, 30)),
    choice('Skip forward', 'skipForward', seconds(5, 10, 15, 30, 60)),
    choice('Rewind when resuming', 'resumeRewind', [[0, 'Off']].concat(seconds(5, 10, 20))),
    choice('Remember the speed', 'rememberSpeed', SWITCH),
    choice('Show time left', 'showsRemainingTime', SWITCH),
    choice('Hide the controls after', 'controlsSeconds', seconds(2, 3, 4, 6, 10)),
    choice('Trailers before movies', 'cinemaMode', SWITCH),
    'Skipping',
  ].concat(Object.keys(SEGMENTS).map((kind) => choice(SEGMENTS[kind], `segmentActions.${kind}`, ACTIONS))),
  Sound: () => {
    const volume = choice('Theme volume', 'backdropMusicVolume', [[20, 'Quiet'], [40, 'Medium'], [75, 'Loud']])
    volume.isWanted = () => prefs.showBackdropMusic
    return [
      'Output',
      choice('Channels', 'audioChannels', [[0, 'Automatic'], [2, 'Stereo'], [6, '5.1']]),
      'Language',
      language('Preferred audio', 'AudioLanguagePreference'),
      choice('Use the file’s own default', 'PlayDefaultAudioTrack', SWITCH),
      choice('Remember what you pick', 'RememberAudioSelections', SWITCH),
      'Music',
      choice('Quality', 'musicBitrate', [[0, 'Original'], [320000, '320 kbps'], [192000, '192 kbps'], [128000, '128 kbps']]),
      choice('Theme music on show pages', 'showBackdropMusic', SWITCH),
      volume,
    ]
  },
  Subtitles: () => [
    'When to show them',
    choice('Subtitles', 'SubtitleMode', MODES),
    language('Preferred language', 'SubtitleLanguagePreference'),
    choice('Remember what you pick', 'RememberSubtitleSelections', SWITCH),
    'Look',
    percent('Size', 'subtitleSize'),
    percent('Height', 'subtitlePosition'),
    choice('Font', 'subtitleFont', FONTS),
    choice('Color', 'subtitleColor', COLOURS),
    choice('Bold', 'subtitleBold', SWITCH),
    choice('Outline', 'subtitleOutline', SWITCH),
    percent('Text strength', 'subtitleOpacity'),
    percent('Background', 'subtitleBackground'),
    'Advanced',
    choice('Burn in when converting', 'burnInSubtitles', SWITCH),
  ],
  Look: () => [
    'Sizes',
    percent('Posters', 'cardSize'),
    percent('Text', 'textSize'),
    'Posters',
    choice('Names underneath', 'showsNames', SWITCH),
    choice('Mark what’s watched', 'showsWatchedMarks', SWITCH),
    'Title pages',
    choice('Titles', 'showsLogos', [[true, 'Logo'], [false, 'Text']]),
  ],
  Home: (page) => ['Rows'].concat(homeOrder().map((id) => homeRow(page, id)), [
    'Next up',
    choice('Forget shows after', 'nextUpDays', [[30, 'A month'], [90, '3 months'], [365, 'A year'], [36500, 'Never']]),
    choice('Include shows you’re rewatching', 'nextUpRewatching', SWITCH),
    'Libraries',
  ], watchable().map((x) => choice(x.Name, `hiddenLibraries.${x.Id}`, [[false, 'Show'], [true, 'Hide']])), choice('Show missing episodes', 'DisplayMissingEpisodes', SWITCH)),
  Account: (page) => [
    'Server',
    fact('Name', serverName()),
    fact('Version', app.account.version),
    fact('Address', page.address = h('span', '', app.account.base)),
    new Setting('Other addresses', null, () => [
      ...(app.account.others || []).map((base) => named(base, button(`Remove ${base}`, () => page.removeAddress(base)))),
      named('add', button('Add another…', () => page.addAddress())),
    ]),
    'You',
    fact('Signed in as', app.account.userName),
    action('Accounts', 'Switch or add an account…', chooseAccount),
    new Setting('Passcode', null, () => [
      app.account.lock && named('remove', button('Remove passcode', () => page.saveLock(null))),
      named('set', button(app.account.lock ? 'Change it…' : 'Set a passcode…', () => page.passcode())),
    ].filter(Boolean)),
    // It brings along a long list of scenes and songs, which nothing else needs.
    Object.assign(action('Wrapped', 'View your year', () => import('./wrapped.js').then((one) => one.openWrapped(page))), { isWanted: isWrappedSeason }),
    action('Password', 'Change it…', () => page.changePassword()),
    action('Quick Connect', 'Sign in another device…', () => page.letIn()),
    action('Requests', 'Seerr…', () => import('./seerr.js').then((module) => module.seerrSettings())),
    action('', 'Sign out', async () => {
      const saved = await signOut()
      start(signInOrChoose())
      if (!saved) open(new Message('The TV couldn’t save every change. Check your accounts after restarting Bloom.', [button('OK', close)]))
    }),
    'This TV',
    action('Saved artwork', 'Clear', () => {
      for (const url of locations(app.account)) {
        remove(`art ${url}`)
        remove(`made ${url}`)
      }
      useClient(app.client)
      page.say('Saved artwork cleared.')
    }),
    fact('Bloom', VERSION),
  ],
}

export class SettingsPage extends Page {
  constructor() {
    super('settings')
    this.built = {}
    this.tabs = new Buttons(Object.keys(TABS).map((name) => Object.assign(button(name, () => this.key('down'), () => this.tab === name), { focused: () => this.show(name) })), 'tabs')
    this.tabs.page = this
    this.sample = h('p', '', 'What brings you to the land\nof the gatekeepers?')
    this.place = h('div', '', this.sample)
    this.preview = h('div', 'preview', this.place)
    // This part stays, and the lines go under it.
    this.head = h('div', 'top', h('div', 'head', h('h1', '', 'Settings'), this.tabs.el), this.preview)
    this.el.appendChild(this.head)
    this.lines = [this.tabs]
    this.show('Playback')
  }
  shown(isNew) {
    refused.tell = (words) => this.say(words)
    // Nothing could be measured before the page was there.
    if (isNew || this.tab === 'Account') this.update()
    refreshPreferences()
  }
  closed() { refused.tell = null; clearTimeout(this.saying); if (this.stopSeason) this.stopSeason() }

  show(name) {
    if (this.tab === name) return
    const { built } = this
    if (this.tab) built[this.tab].el.remove()
    this.tab = name
    if (!built[name]) {
      const all = TABS[name](this), el = h('div', '', all.map((x) => (typeof x === 'string' ? h('h2', '', x) : x.el)))
      built[name] = { el, lines: all.filter((x) => x.make) }
      for (const line of built[name].lines) line.page = this
      if (name === 'Account') this.stopSeason = watchWrappedSeason(() => {
        if (this.tab === 'Account') { this.update(); this.reveal(true) }
      })
    }
    this.el.classList.toggle('previews', name === 'Subtitles')
    this.lines = [this.tabs].concat(built[name].lines)
    this.scroll.appendChild(built[name].el)
    // The lines may be from before something was changed.
    this.update()
    this.scrollTo(0, true)
    arrive(built[name].el, 160)
    this.tabs.refresh()
  }
  /** Everything as it's set now, on the tab that's shown. */
  update() {
    if (this.address) this.address.textContent = app.account.base
    const { lines } = this.built[this.tab], { line } = this
    for (const one of lines) {
      one.update()
      if (one.isWanted) one.el.classList.toggle('gone', !one.isWanted())
    }
    this.lines = [this.tabs].concat(lines.filter((x) => !x.isWanted || x.isWanted()))
    this.at = this.lines.indexOf(line)
    if (line && this.at < 0) { line.blur(); this.focus(this.tabs) }
    this.places.clear()
    // All of them are measured before any of them moves, so that the TV lays out the page only once.
    const wanted = this.lines.slice(1).map((x) => x.measure(x.hasFocus && !x.isApart ? x.list[x.at] : undefined))
    wanted.forEach((x, i) => this.lines[i + 1].place(x))
    if (this.tab === 'Home') this.arrange()
    if (this.tab === 'Subtitles') { this.sample.style.cssText = subtitleStyle(795); this.place.style.bottom = `${Math.round(27 + prefs.subtitlePosition * 2.4)}px` }
  }
  preferencesChanged(keys) {
    this.update()
    // With other words everything is somewhere else.
    if (keys.includes('textSize')) this.reveal(true)
  }
  /** The rows of the home page in their order. Focus stays on the one that was moved. */
  arrange() {
    const { line } = this, rows = this.lines.filter((x) => x.section), order = homeOrder(), sorted = rows.slice().sort((a, b) => order.indexOf(a.section) - order.indexOf(b.section))
    if (rows.every((x, i) => x === sorted[i])) return
    const before = new Map(rows.map((x) => [x, x.el.offsetTop])), { el, lines } = this.built.Home, next = lines[lines.indexOf(rows[rows.length - 1]) + 1]
    // The heading of the group after them, which they stay above.
    const end = Array.from(el.children)[Array.from(el.children).indexOf(next.el) - 1]
    for (const row of sorted) el.insertBefore(row.el, end)
    this.built.Home.lines = sorted.concat(lines.filter((x) => !x.section))
    this.lines = [this.tabs].concat(this.built.Home.lines)
    this.at = this.lines.indexOf(line)
    this.places.clear()
    for (const row of sorted) {
      const way = before.get(row) - row.el.offsetTop
      if (way && row.el.animate) row.el.animate([{ transform: `translateY(${way}px)` }, { transform: 'none' }], { duration: 200, easing: 'ease-out' })
    }
    this.reveal()
  }

  /** The line with focus is in the middle, as far as there are lines above and below it. */
  reveal(isAtOnce) {
    const { line } = this
    if (!line || !this.el.parentNode) return
    if (line === this.tabs) return this.scrollTo(0, isAtOnce)
    const { top, height } = this.placeOf(line)
    if (!height) return
    // What nearly fits stays where it is.
    const all = this.scroll.offsetHeight, most = all < 1110 ? 0 : all - 1080
    this.scrollTo(Math.max(0, Math.min(Math.round(top + height / 2 - (this.head.offsetHeight + 1080) / 2), most)), isAtOnce)
  }
  /** Lines fade out before they go under the title. */
  scrolled(y) { this.head.classList.toggle('over', y > 0) }
  key(key) {
    if (key !== 'up' && key !== 'down') { const isDone = super.key(key); this.isApart = !!this.line && !!this.line.isApart; return isDone }
    const next = this.lines[this.at + (key === 'up' ? -1 : 1)]
    if (next) this.focus(next, this.isApart ? Infinity : this.line.x)
    return true
  }
  back() { return this.line !== this.tabs && this.focus(this.tabs) }

  /** A few words at the foot of the screen, for a while. */
  say(words) {
    clearTimeout(this.saying)
    if (this.said) this.said.remove()
    const said = this.said = arrive(h('div', 'said', h('span', '', words)))
    this.el.appendChild(said)
    this.saying = setTimeout(() => { if (this.said === said) this.said = null; depart(said) }, 5000)
  }
  save(changes) {
    const next = Object.assign({}, app.account, changes)
    if (!remember(next)) { this.say('The TV couldn’t save your changes.'); return false }
    app.account = next
    this.update()
    return true
  }
  addAddress() {
    open(new AskPage(`Another address for ${serverName()}`, { kind: 'url', placeholder: 'Address', button: 'Add' }, async (typed) => {
      close()
      const { account } = app
      this.say('Connecting…')
      try {
        const found = await findServer(typed)
        if (app.account !== account) return
        if (!found) return this.say('There’s no Jellyfin server at that address.')
        if (locations(account).includes(found.base)) return this.say('That address is already here.')
        await checkAddress(account, found.base, () => app.account === account)
        if (app.account !== account || !this.save({ others: (account.others || []).concat(found.base) })) return
        await refreshAddress()
        this.say(app.account && app.account.base === found.base ? 'Added and in use now.' : 'Address added.')
      } catch (e) {
        if (app.account === account) this.say(e.status === 401 ? 'You’re not signed in at that address.' : e.message)
      }
    }))
  }
  removeAddress(base) {
    if (this.save({ others: app.account.others.filter((url) => url !== base) })) this.say('Address removed.')
  }
  passcode() {
    if (!canLock()) return this.say('This TV can’t protect a sign-in with a passcode.')
    const ask = { kind: 'password', placeholder: 'Passcode', button: 'Continue' }
    open(new AskPage('Choose a passcode for this TV', ask, (first) => swap(
      new AskPage('Enter it once more', ask, async (second) => {
        close()
        if (first !== second) return this.say('Those weren’t the same. The passcode hasn’t changed.')
        const { account } = app
        try {
          const lock = await seal(account, first)
          if (account === app.account) this.saveLock(lock)
        } catch (e) { this.say('This TV couldn’t save the passcode.') }
      }))))
  }
  saveLock(lock) {
    if (this.save({ lock })) this.say(lock ? 'Passcode set.' : 'Passcode removed.')
  }
  letIn() {
    open(new AskPage('Code shown on the other device', { placeholder: '000000', button: 'Sign in', kind: 'tel' }, async (code) => {
      close()
      try { await app.client.approveQuickConnect(code.replace(/\D/g, '')); this.say('The other device is signed in') } catch (e) { this.say('That code didn’t work.') }
    }))
  }
  changePassword() {
    const { client } = app, isSecret = { kind: 'password', button: 'Continue' }
    open(new AskPage('Your current password', Object.assign({ placeholder: 'Current password', canBeEmpty: true }, isSecret), (old) => swap(
      new AskPage('Your new password', Object.assign({ placeholder: 'New password' }, isSecret), (first) => swap(
        new AskPage('The new password once more', { kind: 'password', placeholder: 'New password', button: 'Change it' }, async (second) => {
          close()
          if (first !== second) return this.say('Those weren’t the same, so your password hasn’t changed.')
          try { await client.changePassword(old, first); this.say('Password changed. Your other devices have to sign in again.') } catch (e) { this.say(e.status === 403 ? 'Your current password wasn’t right.' : 'The password couldn’t be changed.') }
        }))))))
  }
}

/** Asks for one thing that has to be typed. */
class AskPage extends Page {
  constructor(question, { placeholder, button: name, kind = 'text', canBeEmpty }, done) {
    super('middle')
    const go = () => { const { value } = this.input.el; if (value || canBeEmpty) { this.input.el.blur(); done(value) } }
    this.scroll.appendChild(h('h1', '', question))
    this.input = this.add(new Input(placeholder, () => {}, go))
    this.input.el.type = kind
    this.scroll.appendChild(h('p', 'wrong'))
    this.add(new Buttons([button(name, go)], 'big'))
  }
}
