import test from 'node:test'
import assert from 'node:assert/strict'
import { wait } from './setup.mjs'

const { app, close, open, start, top } = await import('../src/app.js')
const { Groups } = await import('../src/groups.js')
const { HomePage } = await import('../src/pages.js')
const { Page } = await import('../src/ui.js')

const words = (el) => el.words || el.children.map(words).join('')
const labels = (menu) => menu.lines.map((line) => words(line.el))
const group = (name) => ({ GroupId: name.toLowerCase(), GroupName: name, Participants: ['Ada', 'Lee'] })

function setup(t, overrides = {}) {
  const listeners = new Set()
  const sync = {
    isActive: false, participants: [], access: 'CreateAndJoinGroups',
    subscribe(run) { listeners.add(run); return () => listeners.delete(run) },
    change(data) { Object.assign(this, data); listeners.forEach((run) => run()) },
    async lookUp() { return [] },
    ...overrides,
  }
  app.account = { userName: 'Ada' }
  app.sync = sync
  start(new Page())
  t.after(() => { start(new Page()); app.sync = null; assert.equal(listeners.size, 0) })
  return sync
}

test('the TV remote opens SyncPlay beside search and the bar follows the group after the menu closes', async (t) => {
  const sync = setup(t, { create(name) { this.change({ isActive: true, groupName: name, participants: ['Ada'] }) } })
  const home = new HomePage()
  home.load = () => {}
  start(home)
  for (let i = 0; i < 3; i++) home.key('right')
  assert.ok(home.bar.list[home.bar.at].el.classList.contains('find'))
  home.key('right')
  const item = home.bar.list[home.bar.at].el
  assert.equal(words(item), 'SyncPlay')
  home.key('ok')
  await wait(5)
  assert.equal(words(top().status), 'No groups yet')
  assert.deepEqual(labels(top()), ['Start a group', 'Refresh'])
  top().key('ok')
  await wait(5)
  assert.equal(top(), home)
  assert.equal(sync.groupName, 'Ada’s group')
  sync.change({ participants: ['Ada', 'Lee'] })
  assert.equal(words(item), 'SyncPlay · 2')
  home.key('right')
  assert.ok(home.bar.list[home.bar.at].el.classList.contains('me'))
})

test('join-only viewers can refresh, move through all groups and choose one by name', async (t) => {
  let available = [], joined
  setup(t, { access: 'JoinGroups', async lookUp() { return available }, join(found) { joined = found } })
  const menu = open(new Groups())
  await wait(5)
  assert.deepEqual(labels(menu), ['Refresh'])
  available = ['Sunset', 'Sunrise', 'Moon'].map(group)
  menu.key('ok')
  await wait(5)
  assert.deepEqual(labels(menu), ['Join Moon · Ada, Lee', 'Join Sunrise · Ada, Lee', 'Join Sunset · Ada, Lee', 'Refresh'])
  menu.key('up')
  menu.key('up')
  menu.key('ok')
  await wait(5)
  assert.equal(joined, available[1])
  assert.notEqual(top(), menu)
})

test('a disabled account gets an explanation and a way back', async (t) => {
  setup(t, { access: 'None', async lookUp() { return [group('Sunset')] } })
  const menu = open(new Groups())
  await wait(5)
  assert.match(words(menu.status), /can’t use SyncPlay/)
  assert.deepEqual(labels(menu), ['Back'])
  menu.key('ok')
  assert.notEqual(top(), menu)
})

test('waiting and membership changes keep focus, and stepping away still offers the film', async (t) => {
  const sync = setup(t, {
    isActive: true, isWaiting: true, groupName: 'Friday', participants: ['Lee', 'Ada'],
    rejoin() { this.change({ canRejoin: false, isAway: false }) },
    leave() { this.change({ isActive: false }) },
  })
  const menu = open(new Groups())
  assert.equal(words(menu.status), 'Waiting for everyone · Lee, Ada')
  sync.change({ canRejoin: true, isAway: true, participants: ['Ada'] })
  assert.deepEqual(labels(menu), ['Back to the video', 'Leave group'])
  assert.equal(words(menu.line.el), 'Leave group')
  menu.key('up')
  menu.key('ok')
  await wait(5)
  assert.equal(sync.isAway, false)
  open(new Groups()).key('ok')
  await wait(5)
  assert.equal(sync.isActive, false)
})

test('a failed connection can be retried and pressing OK twice only tries to join once', async (t) => {
  let calls = 0, finish
  setup(t, {
    access: 'JoinGroups',
    async lookUp() { if (!calls++) throw new Error('Disconnected'); return [group('Friday')] },
    join() { calls++; return new Promise((resolve) => { finish = resolve }) },
  })
  const menu = open(new Groups())
  await wait(5)
  assert.equal(words(menu.status), 'Disconnected')
  assert.deepEqual(labels(menu), ['Try again'])
  menu.key('ok')
  await wait(5)
  menu.key('ok')
  menu.key('ok')
  assert.equal(calls, 3)
  close()
  const elsewhere = open(new Page())
  finish()
  await wait(5)
  assert.equal(top(), elsewhere)
})
