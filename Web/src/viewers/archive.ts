// Rar, 7z and tar, with the same library that the Mac app uses. It runs beside the page.
import { Archive } from 'libarchive.js'
import { version } from 'libarchive.js/package.json'
import { Unreadable, filesOf, type Files } from './files'

export async function unpack(bytes: Uint8Array): Promise<Files> {
  let worker: Worker | undefined
  const failed = new Promise<never>((_, fail) => {
    Archive.init({ getWorker: () => { worker = new Worker(`/bloom/archive-${version}/worker.js`, { type: 'module' }); worker.onerror = () => fail(new Unreadable()); return worker } })
  })
  try {
    const found = new Map<string, File>()
    // Everything at once: in a rar, getting at one page can mean reading all those before it.
    const all = async () => {
      const archive = await Archive.open(new File([bytes as Uint8Array<ArrayBuffer>], 'book'))
      const collect = (folder: Record<string, unknown>, path: string) => { for (const [name, one] of Object.entries(folder)) if (one instanceof File) found.set(path + name, one); else if (one) collect(one as Record<string, unknown>, `${path}${name}/`) }
      collect(await archive.extractFiles(), '')
    }
    await Promise.race([all(), failed])
    if (!found.size) throw new Unreadable()
    return filesOf([...found.keys()], async (name) => new Uint8Array(await found.get(name)!.arrayBuffer()))
  } catch { throw new Unreadable() } finally { worker?.terminate() }
}
