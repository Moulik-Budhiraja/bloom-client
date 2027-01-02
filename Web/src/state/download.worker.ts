// Keep large video files on disk, with only the current piece in memory.
import { directory, resume, type Job, type Update } from './download-file'

// createSyncAccessHandle is only in the worker library, whose globals conflict with the page's.
interface FileHandle extends FileSystemFileHandle {
  createSyncAccessHandle(): Promise<{
    getSize(): number
    write(data: Uint8Array, options: { at: number }): number
    truncate(size: number): void
    flush(): void
    close(): void
  }>
}
const page = self as unknown as { postMessage(update: Update): void; onmessage: (event: MessageEvent<Job>) => void }
const send = (update: Update) => page.postMessage(update)
const full = 'There isn’t enough space for the download.'

async function transfer(job: Job) {
  const handle = await (await directory()).getFileHandle(job.file, { create: true }) as FileHandle
  if (!handle.createSyncAccessHandle) throw new Error("This browser can't write downloads.")
  const file = await handle.createSyncAccessHandle()
  const write = (data: Uint8Array<ArrayBuffer>, at: number) => {
    if (file.write(data, { at }) !== data.byteLength) throw new Error(full)
  }
  let last = 0
  const update = (sent: Update) => { if (Date.now() - last >= 350) { last = Date.now(); send(sent) } }
  const headers: Record<string, string> = { Authorization: job.authorization }
  const request: RequestInit = { headers, cache: 'no-store', credentials: 'omit', redirect: 'error' }
  try {
    if (job.size) {
      file.truncate(0)
      const { convert } = await import('./smaller')
      await convert(job, job.size, request, write, (progress) => update({ bytes: file.getSize(), total: job.size!.bytes, progress }))
      file.flush()
      const bytes = file.getSize()
      if (!bytes) throw new Error('The browser made an empty file.')
      return { bytes, total: bytes, progress: 1, type: 'video/mp4', complete: true }
    }
    const offset = job.validator && file.getSize() < (job.expected || Infinity) ? file.getSize() : 0
    if (offset) { headers.Range = 'bytes=' + offset + '-'; headers['If-Range'] = job.validator! }
    const stop = new AbortController()
    let timeout = setTimeout(() => stop.abort(), 60_000)
    try {
      const response = await fetch(job.url, { ...request, signal: stop.signal })
      const type = response.headers.get('Content-Type')?.split(';')[0]
      if (response.status === 403) throw new Error("This account can't download that file.")
      if (response.status >= 500 || response.status === 429) throw new TypeError()
      if (!response.ok || !response.body || /text\/html|application\/json/.test(type ?? '')) throw new Error("The server didn't send the file.")
      const { start, total, validator } = resume(response, offset, job.expected, job.validator)
      file.truncate(start)
      const reader = response.body.getReader()
      let bytes = start
      send({ bytes, total, validator, progress: total ? bytes / total : 0 })
      for (;;) {
        clearTimeout(timeout)
        timeout = setTimeout(() => stop.abort(), 60_000)
        const next = await reader.read()
        if (next.done) break
        write(next.value, bytes)
        bytes += next.value.length
        update({ bytes, total, validator, progress: total ? bytes / total : 0 })
      }
      if (!bytes || (total && bytes !== total)) throw new TypeError()
      file.flush()
      return { bytes, total: bytes, progress: 1, type, complete: true }
    } finally { clearTimeout(timeout); stop.abort() }
  } finally { file.close() }
}

page.onmessage = ({ data }) => {
  transfer(data).then(send, (error: Error) => {
    const retry = !data.size && (error instanceof TypeError || error.name === 'AbortError')
    send({ retry, error: retry ? 'Waiting for the server' : error.name === 'QuotaExceededError' || error.message === full ? full : data.size ? 'This browser couldn’t make a smaller copy. Try Original.' : error.message })
  })
}
