import './setup.mjs'
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { Client } from '../src/api.js'
import { Socket } from '../src/socket.js'

const base = 'https://films.example/jellyfin', token = 'tv&1=test'
const client = new Client({ base, token, user: 'ada', version: '10.11.11' })

test('sign-in, playback and group requests use one device and only the clock bypasses the cache', async (t) => {
  const asked = [], stamps = { RequestReceptionTime: '2026-12-26T01:30:00Z', ResponseTransmissionTime: '2026-12-26T01:30:00.010Z' }
  const replies = [{ AccessToken: token }, { Policy: { SyncPlayAccess: 'JoinGroups' } }, [{ GroupId: 'one' }], null, null, stamps, null]
  t.mock.method(globalThis, 'fetch', async (url, options) => {
    asked.push({ url, ...options })
    const data = replies.shift()
    return data ? Response.json(data) : new Response(null, { status: 204 })
  })
  const login = new Client({ base })
  await login.signIn('Ada', 'pass')
  assert.equal(client.deviceId, login.deviceId)
  assert.ok(asked[0].headers.Authorization.includes(`DeviceId="${client.deviceId}"`))
  assert.equal(await client.syncPlayAccess(), 'JoinGroups')
  assert.deepEqual(await client.syncGroups(), [{ GroupId: 'one' }])
  await client.syncPlay('Join', { GroupId: 'one' })
  await client.syncPlay('Leave')
  assert.deepEqual(await client.serverTime(), stamps)
  await client.announce()
  assert.deepEqual(asked.slice(1).map(({ method, url }) => method + ' ' + url.slice(base.length)), [
    'GET /Users/Me', 'GET /SyncPlay/List', 'POST /SyncPlay/Join', 'POST /SyncPlay/Leave', 'GET /GetUtcTime', 'POST /Sessions/Capabilities/Full',
  ])
  assert.ok(asked.slice(1).every((call) => call.headers.Authorization === `MediaBrowser Token="${token}"`))
  assert.deepEqual(JSON.parse(asked[3].body), { GroupId: 'one' })
  assert.equal(asked[4].body, undefined)
  assert.equal(asked[5].cache, 'no-store')
  assert.deepEqual(JSON.parse(asked[6].body).PlayableMediaTypes, ['Video'])
})

/** The server can finish the HTTP request and acknowledge the socket in either order. */
function setup(t, owner = client) {
  t.mock.timers.enable({ apis: ['setTimeout', 'setInterval'] })
  const lines = [], messages = [], connections = [], previous = globalThis.WebSocket
  globalThis.WebSocket = class {
    static OPEN = 1
    constructor(url) { this.url = new URL(url); this.sent = []; this.readyState = 0; lines.push(this) }
    open() { this.readyState = 1; return this.onopen() }
    send(value) { this.sent.push(JSON.parse(value).MessageType) }
    say(MessageType, Data) { this.onmessage({ data: JSON.stringify({ MessageType, Data }) }) }
    close() { if (this.readyState === 3) return; this.readyState = 3; this.onclose() }
  }
  const socket = new Socket(owner)
  socket.onMessage = (message) => messages.push(message)
  socket.onConnect = (first) => connections.push(first)
  t.after(() => { socket.stop(); globalThis.WebSocket = previous })
  t.mock.method(owner, 'announce', async () => {})
  return { socket, lines, messages, connections }
}

test('start waits for the server and the player and delivers group commands only once', async (t) => {
  const { socket, lines, messages, connections } = setup(t)
  const opened = socket.start()
  assert.equal(socket.start(), opened)
  assert.equal(lines.length, 1)
  const [line] = lines
  assert.equal(line.url.protocol, 'wss:')
  assert.equal(line.url.pathname, '/jellyfin/socket')
  assert.equal(line.url.searchParams.get('ApiKey'), token)
  await line.open()
  assert.deepEqual(connections, [])
  line.onmessage({ data: 'bad' })
  line.say('ForceKeepAlive', 10)
  assert.equal(await opened, true)
  line.say('KeepAlive')
  line.say('LibraryChanged', {})
  line.say('SyncPlayGroupUpdate', { Type: 'GroupJoined' })
  line.say('SyncPlayCommand', { Command: 'Pause' })
  assert.deepEqual(messages, [{ type: 'SyncPlayGroupUpdate', data: { Type: 'GroupJoined' } }, { type: 'SyncPlayCommand', data: { Command: 'Pause' } }])
  assert.deepEqual(connections, [true])
  t.mock.timers.tick(5000)
  assert.deepEqual(line.sent, ['KeepAlive', 'KeepAlive', 'KeepAlive'])
})

test('the TV reconnects after standby, ignores old messages and stops retrying on sign-out', async (t) => {
  const { socket, lines, messages, connections } = setup(t, new Client({ base: 'http://films.example:8096', token }))
  const opened = socket.start()
  await lines[0].open()
  assert.equal(lines[0].url.protocol, 'ws:')
  lines[0].say('KeepAlive')
  assert.equal(await opened, true)
  socket.check()
  t.mock.timers.tick(4000)
  assert.equal(lines[0].readyState, 3)
  t.mock.timers.tick(1000)
  assert.equal(lines.length, 2)
  const opening = lines[1].open()
  lines[1].say('KeepAlive')
  await opening
  assert.deepEqual(connections, [true, false])
  lines[0].say('SyncPlayCommand', { Command: 'Stop' })
  lines[1].close()
  socket.stop()
  socket.check()
  t.mock.timers.tick(60000)
  assert.equal(lines.length, 2)
  assert.deepEqual(messages, [])
})

test('a stopped connection and a failed announcement settle without starting a group', async (t) => {
  const { socket, lines, connections } = setup(t)
  let finish
  client.announce.mock.mockImplementationOnce(() => new Promise((resolve) => { finish = resolve }))
  const pending = socket.start(), opening = lines[0].open()
  lines[0].say('KeepAlive')
  socket.stop()
  finish()
  await opening
  assert.equal(await pending, false)
  client.announce.mock.mockImplementationOnce(async () => { throw new Error('offline') })
  const failed = socket.start()
  await lines[1].open()
  assert.equal(await failed, false)
  t.mock.timers.tick(1000)
  const slow = socket.start()
  t.mock.timers.tick(10000)
  assert.equal(await slow, false)
  assert.deepEqual(connections, [])
})
