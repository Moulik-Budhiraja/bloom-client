// Non-zip comics. Even an app running from file:/// can start a worker from a blob.
import { Archive } from 'libarchive.js'

window.viewerArchive = async (bytes) => {
  const url = URL.createObjectURL(new Blob([ARCHIVE_WORKER], { type: 'text/javascript' }))
  let worker, timer
  const failed = new Promise((_, reject) => {
    worker = new Worker(url, { type: 'module' })
    worker.onerror = reject
    timer = setTimeout(reject, 30000)
  })
  const close = () => { clearTimeout(timer); if (worker) worker.terminate() }
  try {
    Archive.init({ getWorker: () => worker })
    const archive = await Promise.race([Archive.open(new File([bytes], 'comic')), failed])
    // Ask for the flat list. Names in a book must never become object properties.
    const entries = await Promise.race([archive.client.listFiles(), failed])
    clearTimeout(timer)
    return {
      names: entries.filter((x) => x.type === 'FILE' && x.size > 0 && x.size < 64000000).map((x) => x.path),
      read: async (path) => new Uint8Array(await (await Promise.race([archive.extractSingleFile(path), failed])).arrayBuffer()),
      close,
    }
  } catch (error) { close(); throw error } finally { URL.revokeObjectURL(url) }
}
