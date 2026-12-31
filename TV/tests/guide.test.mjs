import { test } from 'node:test'
import assert from 'node:assert/strict'
import { wait } from './setup.mjs'
const { app, start, top, close } = await import('../src/app.js')
const { openGuide } = await import('../src/guide.js')
const { Page } = await import('../src/ui.js')
const { pointAt } = await import('../src/pointer.js')

const library = { Name: 'Live TV', Id: 'tv', CollectionType: 'livetv' }
const channels = Array.from({ length: 9 }, (_, i) => ({ Id: String(i), Name: 'Channel ' + i, Type: 'TvChannel' }))
const program = (station, id, from, to) => ({
  Name: 'Program ' + id, Id: id, Type: 'Program', ChannelId: station.Id, ChannelName: station.Name,
  StartDate: new Date(from).toISOString(), EndDate: new Date(to).toISOString(), IsSeries: true, Overview: 'About it.',
})
const makeGuide = (first) => {
  const hour = 3600000, start = Date.parse(first)
  const list = []
  for (const station of channels) {
    if (station.Id === '3') continue
    list.push(program(station, station.Id + 'a', start - hour, start + hour))
    list.push(program(station, station.Id + 'b', start + hour, start + hour * 4))
    list.push(program(station, station.Id + 'c', start + hour * 4, start + hour * 5))
  }
  return { Items: list }
}
function launch(client = {}, tab) {
  start(new Page())
  app.client = Object.assign({
    user: 'user', forget() {}, channels: async () => channels,
    post: async (path, query) => makeGuide(query.minEndDate),
  }, client)
  return openGuide(library, tab)
}
function press(...keys) { keys.forEach((key) => top().key(key)) }

test('the guide uses the selected day and time, clips programs, and follows the remote past the first screen of channels', async () => {
  const requests = []
  const page = launch({ post: async (path, query) => { requests.push({ path, query }); return makeGuide(query.minEndDate) } })
  await wait(10)
  const { path, query } = requests[0]
  assert.equal(path, '/LiveTv/Programs')
  assert.deepEqual(query.channelIds, channels.map((x) => x.Id))
  assert.equal(query.userId, 'user')
  assert.equal(Date.parse(query.maxStartDate) - Date.parse(query.minEndDate), 10800000)
  assert.equal(page.line, page.tabs)
  press('down', 'right', 'ok', 'down', 'left', 'ok')
  await wait(10)
  assert.equal(page.day, 1)
  assert.equal(page.slot, 5)
  assert.equal(requests.length, 2)
  const tomorrow = new Date()
  tomorrow.setDate(tomorrow.getDate() + 1)
  assert.equal(new Date(requests[1].query.minEndDate).toDateString(), tomorrow.toDateString())
  const schedule = page.schedule
  assert.equal(schedule.list.length, 13)
  assert.equal(schedule.list[1].el.style.width, '472px')
  assert.equal(schedule.list[2].el.style.width, '952px')
  press('down', 'right', 'down', 'down')
  assert.equal(schedule.selected.item.Id, '2b')
  press('down')
  assert.equal(schedule.selected.channel.Id, '3')
  assert.equal(schedule.selected.item, null)
  press('down', 'down', 'down', 'down', 'down')
  assert.equal(schedule.selected.channel.Id, '8')
  assert.equal(schedule.first, 4)
  assert.equal(schedule.list.length, 15)
  pointAt(page, { line: schedule, at: 1 })
  assert.equal(schedule.selected.item.Id, '4a')
  press('ok')
  assert.equal(top().item.Id, '4a')
  close()
  await wait(10)
  assert.equal(schedule.selected.item.Id, '4a')
  assert.equal(page.back(), true)
  assert.equal(page.line, page.tabs)
  assert.equal(page.back(), false)
  close()
})

test('the recording request carries the server’s defaults once, and a failure allows retry', async () => {
  const defaults = { ProgramId: '0b', PrePaddingSeconds: 35, RecordNewOnly: false }, sent = []
  const page = launch({
    get: async (path, params) => { assert.equal(path, '/LiveTv/Timers/Defaults'); assert.deepEqual(params, { programId: '0b' }); return defaults },
    post: async (path, body) => {
      if (path === '/LiveTv/Programs') return makeGuide(body.minEndDate)
      sent.push({ path, body })
      if (sent.length === 1) throw new Error('Offline')
    },
  })
  await wait(10)
  press('down', 'down', 'down', 'right', 'ok', 'ok', 'ok')
  await wait(10)
  assert.deepEqual(sent, [{ path: '/LiveTv/Timers', body: defaults }])
  assert.match(top().status.words, /schedule/)
  press('down', 'ok')
  await wait(10)
  assert.deepEqual(sent[1], { path: '/LiveTv/SeriesTimers', body: defaults })
  assert.equal(top(), page)
  close()
})

test('scheduled recordings use the right cancellation endpoint and keep unaffected results on transient errors', async () => {
  const sent = [], timers = [{ Id: 'later', Name: 'Next', StartDate: '2099-03-01' }, { Id: 'first', Name: 'First', StartDate: '2099-01-01' }]
  let away = false
  const page = launch({
    get: async (path) => {
      if (path === '/LiveTv/Timers') return { Items: timers.slice() }
      if (away) throw new Error('Not connected')
      return { Items: [{ Id: 'series', Name: 'More episodes', RecordNewOnly: true }] }
    },
    send: async (...args) => { sent.push(args) },
  }, 'Scheduled')
  await wait(10)
  assert.equal(page.rows.get('Coming up').items[0].Id, 'first')
  press('down', 'ok', 'ok')
  await wait(10)
  assert.deepEqual(sent[0], ['DELETE', '/LiveTv/Timers/first'])
  away = true
  press('down', 'ok', 'ok')
  await wait(10)
  assert.deepEqual(sent[1], ['DELETE', '/LiveTv/SeriesTimers/series'])
  assert.equal(page.rows.get('Series').items.length, 1)
  assert.equal(page.status.words, 'Not connected')
  close()
})

test('a slow answer cannot displace another tab, and completed recordings are available too', async () => {
  let finish, asked
  const page = launch({
    post: async () => new Promise((resolve) => { finish = resolve }),
    get: async (path, query) => {
      asked = { path, query }
      return { Items: [{ Id: 'one', Name: 'One', Type: 'Recording' }, { Id: 'two', Name: 'Two', Type: 'Recording', Status: 'InProgress' }] }
    },
  })
  await wait(10)
  press('right', 'ok', 'down')
  await wait(10)
  finish({ Items: [] })
  await wait(10)
  assert.equal(asked.path, '/LiveTv/Recordings')
  assert.equal(asked.query.isInProgress, undefined)
  assert.equal(page.schedule, null)
  const grid = page.rows.get('Recordings')
  assert.equal(grid.count, 2)
  assert.equal(grid.draw(grid.items[1]).line, 'Recording now')
  close()
})

test('an empty guide still offers dates and tabs, and On now separates channels and kinds of programs', async () => {
  const page = launch({
    channels: async () => [],
    get: async (path, query) => ({ Items: query.isAiring || query.isSports ? [program(channels[3], 'game', Date.now() - 1000, Date.now() + 100000)] : [] }),
  })
  await wait(10)
  assert.match(page.status.words, /no channels/)
  app.client.channels = async () => channels
  press('left', 'ok')
  await wait(10)
  assert.deepEqual([...page.rows.keys()], ['Playing now', 'Channels', 'Sports'])
  press('down', 'ok')
  assert.equal(top().item.Id, 'game')
  assert.equal(top().lines[0].list[0].el.firstChild.words, 'Watch')
  close()
  close()
  assert.equal(page.request, null)
})

test('left and right page through time without losing the channel. Details and Back keep that selection', async () => {
  const page = launch()
  await wait(10)
  press('down', 'right', 'ok')
  await wait(10)
  press('down', 'down', 'right', 'down', 'down', 'down', 'down')
  assert.equal(page.schedule.selected.item.Id, '4b')
  press('right')
  await wait(10)
  assert.equal(page.line, page.schedule)
  assert.equal(page.schedule.selected.item.Id, '4a')
  assert.equal(page.slot, 7)
  press('ok', 'down', 'down', 'ok')
  assert.ok(top().el.classList.contains('metadata'))
  close()
  close()
  await wait(10)
  assert.equal(page.schedule.selected.item.Id, '4a')
  press('left', 'left')
  await wait(10)
  assert.equal(page.slot, 6)
  assert.equal(page.schedule.selected.item.Id, '4b')
  close()
})

test('leaving before timer defaults arrive does not start a recording', async () => {
  let finish, sent = 0
  launch({
    get: async () => new Promise((resolve) => { finish = resolve }),
    post: async (path, body) => {
      if (path === '/LiveTv/Programs') return makeGuide(body.minEndDate)
      sent++
    },
  })
  await wait(10)
  press('down', 'down', 'down', 'right', 'ok', 'ok')
  close()
  finish({ ProgramId: '0b' })
  await wait(10)
  assert.equal(sent, 0)
  close()
})

test('a guide left open through midnight updates the day labels and keeps the same channel', async (t) => {
  t.mock.timers.enable({ apis: ['Date'], now: new Date(2026, 11, 31, 23, 58).getTime() })
  const page = launch()
  await wait(10)
  const tomorrow = () => page.days.list[1].el.firstChild.words
  const before = tomorrow()
  press('down', 'down', 'down', 'down')
  assert.equal(page.schedule.selected.channel.Id, '1')
  t.mock.timers.tick(4 * 60000)
  await page.shown()
  assert.notEqual(tomorrow(), before)
  assert.equal(page.schedule.selected.channel.Id, '1')
  assert.equal(page.start, new Date(2027, 0, 1).getTime())
  close()
})

test('a newly started recording does not displace the selection in Recordings', async () => {
  let list = [{ Id: 'a', Name: 'A' }, { Id: 'b', Name: 'B' }]
  const page = launch({ get: async () => ({ Items: list }) }, 'Recordings')
  await wait(10)
  press('down', 'right')
  assert.equal(page.line.items[page.line.at].Id, 'b')
  list = [{ Id: 'c', Name: 'C', Status: 'InProgress' }].concat(list)
  await page.shown()
  assert.equal(page.line.items[page.line.at].Id, 'b')
  close()
})

test('moving past the last program crosses into the next day with the same channel selected', async (t) => {
  t.mock.timers.enable({ apis: ['Date'], now: new Date(2026, 11, 31, 21, 10).getTime() })
  const page = launch()
  await wait(10)
  press('down', 'down', 'down', 'down', 'right', 'right')
  await wait(10)
  assert.equal(page.day, 1)
  assert.equal(page.schedule.selected.item.Id, '1a')
  press('left', 'left')
  await wait(10)
  assert.equal(page.day, 0)
  assert.equal(page.schedule.selected.item.Id, '1b')
  close()
})
