// Jellyfin sends group changes, and what other devices ask of the TV, over its own session. Without this line it isn't offered to them.
const WANTED = ['SyncPlayCommand', 'SyncPlayGroupUpdate', 'Play', 'Playstate', 'GeneralCommand', 'UserDataChanged']

export class Socket {
  constructor(client, commands = () => []) {
    this.client = client
    this.commands = commands
    this.first = true
    this.delay = 1000
  }

  /** Starting or joining a group needs both a registered socket and a video player. */
  start() {
    if (this.socket) return this.opening
    if (!this.client.token || typeof WebSocket === 'undefined') return Promise.resolve(false)
    clearTimeout(this.retry)
    this.active = true
    const opening = this.opening = new Promise((resolve) => { this.finish = resolve })
    let socket
    try {
      const url = this.client.url('/socket', { ApiKey: this.client.token }).replace(/^http/i, 'ws')
      socket = this.socket = new WebSocket(url)
    } catch (e) {
      this.lost()
      return opening
    }
    let announced = false, heard = false, ready = false
    const connected = () => {
      if (!announced || !heard || ready || this.socket !== socket) return
      ready = true
      clearTimeout(this.timeout)
      this.delay = 1000
      const first = this.first
      this.first = false
      this.finish(true)
      if (this.onConnect) this.onConnect(first)
    }
    this.timeout = setTimeout(() => this.lost(), 10000)
    socket.onopen = async () => {
      if (this.socket !== socket) return
      this.keepAlive(30)
      try { await this.client.announce(this.commands()) } catch (e) {
        if (this.socket === socket) this.lost()
        return
      }
      announced = true
      connected()
    }
    socket.onmessage = (event) => {
      if (this.socket !== socket) return
      let message
      try { message = JSON.parse(event.data) } catch (e) { return }
      if (!message || !message.MessageType) return
      clearTimeout(this.doubt)
      heard = true
      connected()
      if (this.socket !== socket) return
      const { MessageType: type, Data: data } = message
      if (type === 'ForceKeepAlive') this.keepAlive(Math.max(5, Math.min(30, Number(data) / 2 || 30)))
      if (this.onMessage && WANTED.includes(type)) this.onMessage({ type, data })
    }
    socket.onerror = socket.onclose = () => { if (this.socket === socket) this.lost() }
    return opening
  }

  /** A TV coming out of standby can still think the old connection is open. */
  check() {
    if (!this.active) return
    if (!this.socket || this.socket.readyState !== WebSocket.OPEN) {
      this.close()
      this.start()
      return
    }
    clearTimeout(this.doubt)
    this.doubt = setTimeout(() => this.lost(), 4000)
    try { this.socket.send('{"MessageType":"KeepAlive"}') } catch (e) { this.lost() }
  }

  keepAlive(seconds) {
    clearInterval(this.beat)
    this.beat = setInterval(() => this.check(), seconds * 1000)
    this.check()
  }

  lost() {
    this.close()
    if (!this.active) return
    this.retry = setTimeout(() => this.start(), this.delay)
    this.delay = Math.min(this.delay * 2, 30000)
  }

  close() {
    clearInterval(this.beat)
    clearTimeout(this.timeout)
    clearTimeout(this.doubt)
    clearTimeout(this.retry)
    if (this.finish) this.finish(false)
    const socket = this.socket
    this.socket = null
    if (socket) socket.close()
  }

  stop() {
    this.active = false
    this.first = true
    this.delay = 1000
    this.close()
  }
}
