// Runs the web version against a Jellyfin server, laid out as it is on the real one: Bloom at the front, Jellyfin's own pages in /web/, and everything else the server.
//   JELLYFIN=http://localhost:8096 PORT=8100 npm run dev
import { createServer, request } from 'node:http'
import { connect } from 'node:net'
import { existsSync, readFileSync, watch } from 'node:fs'
import { extname, join, normalize } from 'node:path'
import { buildApp } from './build.mjs'

const server = new URL(process.env.JELLYFIN || 'http://localhost:8096'), port = Number(process.env.PORT || 8100)
const types = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.css': 'text/css', '.woff2': 'font/woff2', '.wasm': 'application/wasm', '.png': 'image/png', '.svg': 'image/svg+xml', '.webmanifest': 'application/manifest+json' }
const native = new URL('server/native.js', import.meta.url)

let { out } = await buildApp({ minify: false }), timer
for (const folder of ['src', '../Wrapped']) watch(new URL(folder, import.meta.url), { recursive: true }, () => {
  clearTimeout(timer)
  timer = setTimeout(() => buildApp({ minify: false }).then(() => console.log('Built'), (error) => console.error(error.message)), 150)
})

function file(response, path) {
  if (!existsSync(path)) { response.writeHead(404); return response.end() }
  response.writeHead(200, { 'Content-Type': types[extname(path)] || 'application/octet-stream', 'Cache-Control': 'no-cache' })
  response.end(readFileSync(path))
}

function pass(incoming, response, change) {
  const headers = { ...incoming.headers, host: server.host }
  if (change) delete headers['accept-encoding']
  const outgoing = request({ host: server.hostname, port: server.port || 80, method: incoming.method, path: incoming.url, headers }, (answer) => {
    if (!change || !(answer.headers['content-type'] || '').includes('text/html')) { response.writeHead(answer.statusCode, answer.headers); return answer.pipe(response) }
    const parts = []
    answer.on('data', (part) => parts.push(part)).on('end', () => {
      const text = Buffer.from(change(Buffer.concat(parts).toString()))
      response.writeHead(answer.statusCode, { ...answer.headers, 'content-length': text.length })
      response.end(text)
    })
  })
  outgoing.on('error', () => { if (!response.headersSent) response.writeHead(502); response.end() })
  incoming.on('close', () => { if (!incoming.complete) outgoing.destroy() })
  response.on('close', () => outgoing.destroy())
  incoming.pipe(outgoing)
}

const web = createServer((incoming, response) => {
  const { pathname } = new URL(incoming.url, 'http://bloom')
  if (pathname === '/') return file(response, out + 'index.html')
  if (pathname === '/bloom/offline.js') response.setHeader('Service-Worker-Allowed', '/')
  if (pathname === '/bloom/native.js') return file(response, native.pathname)
  if (pathname.startsWith('/bloom/')) return file(response, join(out, normalize(pathname)))
  if (pathname === '/web/' || pathname === '/web/index.html') return pass(incoming, response, (page) => page.replace('<head>', '<head><script src="/bloom/native.js"></script>'))
  pass(incoming, response)
})
web.on('upgrade', (incoming, socket, head) => {
  const outgoing = connect(Number(server.port || 80), server.hostname, () => {
    outgoing.write(`${incoming.method} ${incoming.url} HTTP/1.1\r\n` + Object.entries({ ...incoming.headers, host: server.host }).map(([name, value]) => `${name}: ${value}`).join('\r\n') + '\r\n\r\n')
    outgoing.write(head)
    socket.pipe(outgoing).pipe(socket)
  })
  outgoing.on('error', () => socket.destroy())
  socket.on('error', () => outgoing.destroy())
})
web.listen(port, '127.0.0.1', () => console.log(`Bloom is at http://localhost:${port}, in front of ${server.href}`))
