import { withQuery, type Client } from './client'

export interface Message { type: string; data: any }

/** The server's live connection: library changes, remote control and SyncPlay. It comes back by itself whenever it's cut. */
export class Socket {
  onMessage?: (message: Message) => void
  /** Called after each connection, also when it was cut and is back. */
  onConnect?: () => void
  private socket: WebSocket | null = null
  private beat = 0
  private retry = 0
  private delay = 1000
  private isOn = false

  constructor(private client: Client) {}

  start() { if (!this.isOn) { this.isOn = true; this.connect() } }
  stop() {
    this.isOn = false
    clearTimeout(this.retry)
    this.close()
  }
  /** After the computer slept, a connection can look open for a while though nothing comes through it anymore. */
  restart() { if (this.isOn) { clearTimeout(this.retry); this.close(); this.delay = 1000; this.connect() } }

  private close() {
    clearInterval(this.beat)
    const old = this.socket
    this.socket = null
    old?.close()
  }

  private connect() {
    const url = new URL(withQuery('/socket', { ApiKey: this.client.token, deviceId: this.client.deviceId }), location.href)
    url.protocol = url.protocol === 'https:' ? 'wss:' : 'ws:'
    const socket = this.socket = new WebSocket(url)
    const started = Date.now()
    socket.onopen = () => { this.send('KeepAlive'); this.onConnect?.() }
    socket.onmessage = (event) => {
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
      if (Date.now() - started > 30_000) this.delay = 1000
      this.retry = window.setTimeout(() => this.connect(), this.delay)
      this.delay = Math.min(this.delay * 2, 30_000)
    }
  }

  private keepAlive(seconds: number) {
    clearInterval(this.beat)
    this.send('KeepAlive')
    this.beat = window.setInterval(() => this.send('KeepAlive'), seconds * 1000)
  }
  private send(type: string) { if (this.socket?.readyState === WebSocket.OPEN) this.socket.send(JSON.stringify({ MessageType: type })) }
}
