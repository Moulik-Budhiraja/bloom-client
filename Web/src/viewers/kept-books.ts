// The last readable copy of a book. Like the pages around it, it's removed on sign-out.
import { ServerError, type Client } from '../api/client'
import { client } from '../state/accounts'
import { disk } from '../state/storage'

interface Copy { file: Blob; mark?: string }
function mark(response: Response) {
  const tag = response.headers.get('ETag')
  if (tag && !tag.startsWith('W/')) return tag
  const date = response.headers.get('Last-Modified')
  const size = response.status === 206 ? response.headers.get('Content-Range')?.split('/')[1] : response.headers.get('Content-Length')
  return date && size && Number(size) > 0 ? date + '/' + size : undefined
}

async function collect(response: Response, signal: AbortSignal) {
  const reader = response.body?.getReader(), parts: BlobPart[] = []
  if (!reader || response.status !== 200) throw new ServerError('badReply', 'The server didn’t send the whole book.')
  const cancel = () => reader.cancel().catch(() => {})
  signal.addEventListener('abort', cancel, { once: true })
  try {
    for (let part = await reader.read(); !part.done; part = await reader.read()) parts.push(part.value)
  } catch { throw new ServerError('unreachable', "Can't reach the server.") }
  finally { signal.removeEventListener('abort', cancel) }
  return new Blob(parts)
}

export async function readBook<T>(id: string, owner: Client, signal: AbortSignal, open: (bytes: Uint8Array) => Promise<T>): Promise<T> {
  const key = owner.accountKey + '/book/' + id, path = '/Items/' + id + '/Download'
  const active = () => !signal.aborted && client.peek() === owner
  const check = () => { if (!active()) throw new DOMException('Closed', 'AbortError') }
  const read = async (file: Blob) => { const bytes = await file.arrayBuffer(); check(); return open(new Uint8Array(bytes)) }
  const before = await disk.read<Copy>(key)
  check()
  let copy: Copy
  try {
    // A range-aware server only needs to send one byte to identify an unchanged book.
    let response = before && await owner.send('GET', path, {}, undefined, signal, 5, 'bytes=0-0')
    if (before && response?.status === 206) {
      response.body?.cancel().catch(() => {})
      if (before.mark && before.mark === mark(response)) {
        try { return await read(before.file) } catch { check() }
      }
      response = undefined
    }
    check()
    response ??= await owner.send('GET', path, {}, undefined, signal, 120)
    copy = { file: await collect(response, signal), mark: mark(response) }
  } catch (error) {
    if (error instanceof ServerError) {
      if ([401, 403, 404].includes(error.status)) await disk.remove(key)
      if (error.status === 403) throw new ServerError('refused', "Your account isn't allowed to download books.", 403)
      if (before && (error.kind === 'unreachable' || error.status >= 500)) return read(before.file)
    }
    throw error
  }
  const result = await read(copy.file)
  if (active()) disk.write(key, copy)
  return result
}
