// Reads a film beside the page, so that nothing on it waits for that.
import { Program } from './film/decoder'
import { Reader, type Said, type Wanted } from './film/read'

declare const DECODERS: Record<string, string>
export type Told = { open: Wanted; takes: string[] } | { seek: number; delay?: number; turn: number; until: number; /** The browser has nothing any more, not even what the pieces are. */ isNew?: boolean } | { reach: number } | { expect: number; request?: number }

const page = self as unknown as { postMessage(said: Said, given: Transferable[]): void; onmessage: ((event: MessageEvent<Told>) => void) | null }
let reader: Reader | null = null

page.onmessage = ({ data }) => {
  if ('open' in data) {
    const { open, takes } = data
    reader = new Reader(open, {
      say: (said, given = []) => page.postMessage(said, given),
      // The page asks the browser about the picture. That isn't possible everywhere from here.
      takes: (type) => type.startsWith('video') || takes.includes(type),
      decoder: (name) => {
        const worker = new Worker(DECODERS[name]), program = new Program(worker, name)
        worker.onmessage = ({ data }) => program.hear(data)
        worker.onerror = (event) => { event.preventDefault(); program.broke(event.message || "The sound can't be decoded") }
        return program
      },
    })
    reader.open()
  } else if ('expect' in data) reader?.expect(data.expect, data.request)
  else if ('seek' in data) reader?.seek(data.turn, data.seek, data.until, data.isNew, data.delay); else reader?.reach(data.reach)
}
