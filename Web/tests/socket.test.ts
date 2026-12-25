import { wait } from './setup'
import assert from 'node:assert/strict'
import { after, test } from 'node:test'
import type { Client } from '../src/api/client'
import { Socket } from '../src/api/socket'

let ahead = 0
const clock = Date.now
Date.now = () => clock() + ahead
/** The server's end answers, unless nothing gets through anymore. */
class Line {
  static OPEN = 1
  static all = new Map<string, Line[]>()
  isDead = false
  readyState = 0
  onopen?: () => void; onclose?: () => void; onmessage?: (event: { data: string }) => void
  constructor(url: URL) { const own = url.searchParams.get('ApiKey')!; Line.all.set(own, [...Line.all.get(own) ?? [], this]); setTimeout(() => { this.readyState = 1; this.onopen?.() }) }
  send(text: string) { if (!this.isDead) setTimeout(() => this.say(JSON.parse(text).MessageType)) }
  say(MessageType: string, Data?: unknown) { this.onmessage?.({ data: JSON.stringify({ MessageType, Data }) }) }
  close() { this.readyState = 3; setTimeout(() => this.onclose?.()) }
}
globalThis.WebSocket = Line as never
const sockets: Socket[] = []
const start = async (token: string) => { const made = new Socket({ token } as Client); sockets.push(made); made.start(); await wait(20); return { socket: made, lines: () => Line.all.get(token)! } }
after(() => { for (const one of sockets) one.stop() })

test('a connection is only made anew when nothing comes through it anymore', async () => {
  const [alive, dead, quiet] = await Promise.all(['alive', 'dead', 'quiet'].map(start))
  let connections = 0
  dead.socket.onConnect = () => { connections++ }
  quiet.lines()[0].say('ForceKeepAlive', 10)
  await wait(20)
  dead.lines()[0].isDead = quiet.lines()[0].isDead = true
  ahead += 90_000
  alive.socket.check()
  dead.socket.check()
  await wait(4200)
  assert.deepEqual([alive.lines().length, dead.lines().length, connections, quiet.lines().length], [1, 2, 1, 1])
  // Without anyone asking, it's noticed the next time that something is due.
  await wait(1000)
  assert.deepEqual([alive.lines().length, quiet.lines().length], [1, 2])
})
