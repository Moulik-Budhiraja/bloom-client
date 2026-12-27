// SyncPlay on the TV. As in the other menus, Up and Down choose an action and Back closes the menu.
import { app, close, top } from './app.js'
import { Buttons, button, h, Page } from './ui.js'

/** A library's bar can come back even after the page stopped showing. */
export function watchGroup(bar) {
  const label = bar.groups, sync = app.sync
  if (!label || !sync || bar.release) return
  const update = () => {
    const { isActive, participants } = sync
    const text = isActive ? `SyncPlay · ${participants.length}` : 'SyncPlay'
    if (label.el.textContent === text) return
    label.el.textContent = text
    label.el.classList.toggle('on', isActive)
    if (bar.hasFocus && bar.at >= bar.list.indexOf(label)) bar.focus()
  }
  update()
  const stop = sync.subscribe(update)
  bar.release = () => { stop(); bar.release = null }
}

export class Groups extends Page {
  constructor() {
    super('menu groups')
    this.sync = app.sync
    this.groups = []
    this.title = this.scroll.appendChild(h('h1', '', 'SyncPlay'))
    this.status = this.scroll.appendChild(h('p', 'quiet'))
  }
  get current() { return top() === this && app.sync === this.sync }
  shown() {
    if (!this.stop) this.stop = this.sync.subscribe(() => { if (this.current && !this.busy) this.draw() })
    if (this.sync.isActive) this.draw(); else this.refresh()
  }
  hidden() { if (this.stop) this.stop(); this.stop = null }

  refresh() {
    return this.ask('Looking for groups…', async () => {
      const groups = await this.sync.lookUp()
      this.groups = groups.slice().sort((a, b) => a.GroupName.localeCompare(b.GroupName))
    }, true)
  }
  async ask(words, run, stays) {
    if (this.busy || !this.current) return
    this.busy = true
    this.status.textContent = words
    this.problem = null
    try {
      await run()
      if (!stays && this.current) return close()
    } catch (error) {
      this.problem = this.sync.error || (error && error.message) || 'Couldn’t reach the group.'
    } finally {
      this.busy = false
      if (this.current) this.draw()
    }
  }

  draw() {
    const { sync, groups } = this, problem = this.problem || sync.error
    // People joining or leaving shouldn't move focus from the action the remote is on.
    const selected = this.line && this.line.action
    this.at = -1
    while (this.lines.length) this.drop(this.lines[this.lines.length - 1])
    const choice = (label, run, key = label) => {
      const line = this.add(new Buttons([button(h('span', '', label), run)]))
      line.action = key
    }
    this.title.textContent = sync.isActive ? sync.groupName : 'SyncPlay'
    if (sync.isActive) {
      const state = sync.isAway ? 'You stepped away' : sync.isWaiting ? 'Waiting for everyone' : 'Watching together'
      this.status.textContent = [problem || state, sync.participants.join(', ')].filter(Boolean).join(' · ')
      if (sync.canRejoin) choice('Back to the video', () => this.ask('Opening the video…', () => sync.rejoin()))
      choice('Leave group', () => this.ask('Leaving…', () => sync.leave()))
    } else if (sync.access === 'None') {
      this.status.textContent = 'This account can’t use SyncPlay.'
      choice('Back', close)
    } else if (problem) {
      this.status.textContent = problem
      choice('Try again', () => this.refresh())
    } else {
      this.status.textContent = groups.length ? (groups.length === 1 ? '1 group' : `${groups.length} groups`) : 'No groups yet'
      if (sync.access === 'CreateAndJoinGroups') choice('Start a group', () => this.ask('Starting a group…', () => sync.create(app.account.userName ? `${app.account.userName}’s group` : 'My group')))
      for (const group of groups) {
        const who = (group.Participants || []).join(', ')
        choice([`Join ${group.GroupName}`, who].filter(Boolean).join(' · '), () => this.ask('Joining…', () => sync.join(group)), group.GroupId)
      }
      choice('Refresh', () => this.refresh())
    }
    this.focus(this.lines.find((line) => line.action === selected) || this.lines[0])
  }
}
