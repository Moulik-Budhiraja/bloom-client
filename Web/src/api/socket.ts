import { withQuery, type Client } from './client'

export interface Message { type: string; data: any }

/** The server's live connection: library changes, remote control and SyncPlay. It comes back by itself whenever it's cut. */
export class Socket {
  onMessage?: (message: Message) => void
  /** Called after each connection, also when it was cut and is back. */
  onConnect?: () => void
  onDisconnect?: () => void
  private socket: WebSocket | null = null
  private beat = 0
  private retry = 0
  private delay = 1000
  /** When something last came through. */
  private heard = 0
  private doubt = 0
  private isOn = false

  constructor(private client: Client) {}

  start() { if (!this.isOn) { this.isOn = true; this.connect() } }
  stop() {
    this.isOn = false
    clearTimeout(this.retry)
    this.close()
  }
  /** After the computer slept, a connection can look open for a while though nothing comes through it anymore. The server answers when it's still there. */
  check() {
    const asked = Date.now()
    if (this.socket?.readyState !== WebSocket.OPEN) return this.restart()
    this.send('KeepAlive')
    clearTimeout(this.doubt)
    this.doubt = window.setTimeout(() => { if (this.heard < asked) this.restart() }, 4000)
  }
  restart() { if (this.isOn) { clearTimeout(this.retry); this.close(); this.delay = 1000; this.connect() } }

  private close() {
    clearInterval(this.beat)
    clearTimeout(this.doubt)
    const old = this.socket
    this.socket = null
    old?.close()
  }

  private connect() {
    if (!this.client.token) return
    const url = new URL(withQuery((this.client.base ?? '') + '/socket', { ApiKey: this.client.token }), location.href)
    url.protocol = url.protocol === 'https:' ? 'wss:' : 'ws:'
    const socket = this.socket = new WebSocket(url)
    const started = Date.now()
    socket.onopen = () => { if (this.socket !== socket) return; this.heard = Date.now(); this.send('KeepAlive'); this.onConnect?.() }
    socket.onmessage = (event) => {
      if (this.socket !== socket) return
      this.heard = Date.now()
      let message: { MessageType?: string; Data?: unknown }
      try { message = JSON.parse(event.data) } catch { return }
      if (message.MessageType === 'ForceKeepAlive') return this.keepAlive(Math.max(5, (Number(message.Data) || 60) / 2))
      if (message.MessageType && message.MessageType !== 'KeepAlive') this.onMessage?.({ type: message.MessageType, data: message.Data })
    }
    socket.onclose = () => {
      if (this.socket !== socket) return
      this.socket = null
      clearInterval(this.beat)
      if (!this.isOn) return
      this.onDisconnect?.()
      if (Date.now() - started > 30_000) this.delay = 1000
      this.retry = window.setTimeout(() => this.connect(), this.delay)
      this.delay = Math.min(this.delay * 2, 30_000)
    }
  }

  private keepAlive(seconds: number) {
    clearInterval(this.beat)
    this.send('KeepAlive')
    // Browsers let a page that's out of sight do this only once a minute.
    this.beat = window.setInterval(() => { if (Date.now() - this.heard > Math.max(75, seconds * 2.5) * 1000) this.restart(); else this.send('KeepAlive') }, seconds * 1000)
  }
  private send(type: string) { if (this.socket?.readyState === WebSocket.OPEN) this.socket.send(JSON.stringify({ MessageType: type })) }
}
