// Samsung's connection tool and the certificates Tizen gives to developers, from the current Tizen Studio.
import { createHash } from 'node:crypto'
import { chmodSync, existsSync, mkdirSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { unzipSync } from 'fflate'

const studio = 'https://download.tizen.org/sdk/tizenstudio/official'

async function get(url) {
  const answer = await fetch(url)
  if (!answer.ok) throw new Error(`${url} answered ${answer.status}`)
  return new Uint8Array(await answer.arrayBuffer())
}

/// The folder with one package's files, downloaded the first time.
export async function tool(folder, name) {
  const to = join(folder, name)
  if (existsSync(join(to, 'pkginfo.manifest'))) return join(to, 'data/tools')
  const list = new TextDecoder().decode(await get(`${studio}/pkg_list_${process.platform == 'darwin' ? 'macos' : 'ubuntu'}-64`))
  const entry = list.split(/\n\s*\n/).find(e => e.trim().split('\n')[0].trim() == `Package : ${name}`)
  const value = key => entry.match(new RegExp(`^${key} : (.*)$`, 'm'))[1].trim()
  const zip = await get(studio + value('Path'))
  if (createHash('sha256').update(zip).digest('hex') != value('SHA256')) throw new Error(`The download of ${name} is damaged`)
  const files = Object.entries(unzipSync(zip)).filter(([f]) => !f.endsWith('/'))
  // The manifest goes last, so a download that was cut off starts again.
  files.sort(([a], [b]) => (a == 'pkginfo.manifest') - (b == 'pkginfo.manifest'))
  for (const [file, data] of files) {
    mkdirSync(dirname(join(to, file)), { recursive: true })
    writeFileSync(join(to, file), data)
  }
  if (name == 'sdb') chmodSync(join(to, 'data/tools/sdb'), 0o755)
  return join(to, 'data/tools')
}
