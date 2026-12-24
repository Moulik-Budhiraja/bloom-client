// Signs the built app and puts it on a Samsung TV: node install.js <folder with the app> <the TV's address>
// An address like emulator-26101 is a TV emulator that's already running.
import { execFileSync } from 'node:child_process'
import { mkdirSync, writeFileSync } from 'node:fs'
import { homedir } from 'node:os'
import { join } from 'node:path'
import { samsung, tizen } from './certificates.js'
import { pack } from './sign.js'
import { tool } from './tools.js'

const id = 'bL0omTv7aQ.Bloom'
const [app, address] = process.argv.slice(2)
const emulator = address.startsWith('emulator')
const folder = join(homedir(), process.platform == 'darwin' ? 'Library/Application Support/Bloom TV' : '.bloom-tv')
mkdirSync(folder, { recursive: true, mode: 0o700 })

const stop = text => {
  console.log(text)
  process.exit(1)
}

if (!emulator) {
  const answer = await fetch(`http://${address}:8001/api/v2/`, { signal: AbortSignal.timeout(5000) }).then(r => r.json(), () => null)
  if (!answer) stop(`Nothing answers at ${address}. Is the TV on, and on the same network?`)
  const { name, modelName, developerMode, developerIP } = answer.device
  console.log(`${name} (${modelName})`)
  if (developerMode == '0')
    stop('Developer mode is off. On the TV, open Apps, press 1 2 3 4 5, turn it on and enter the address of this Mac. Then hold the power button until the TV restarts.')
  if (developerIP) console.log(`Developer mode is on for ${developerIP}`)
}

const sdb = join(await tool(folder, 'sdb'), 'sdb')
const run = (...args) => execFileSync(sdb, args, { encoding: 'utf8', timeout: 300_000 })
const target = emulator ? address : `${address}:26101`
if (!emulator) {
  const answer = run('connect', target)
  if (!/connected to|already connected/.test(answer)) stop(`The TV refused the connection. Is this Mac's address the one entered in Developer mode?\n${answer.trim()}`)
}
const tv = (...args) => run('-s', target, ...args)

const facts = Object.fromEntries(tv('capability').split('\n').map(l => l.trim().split(':')).filter(p => p.length > 1))
const version = parseFloat(facts.platform_version)
console.log(`Tizen ${facts.platform_version}`)
if (version < 4) stop('Bloom needs a TV from 2018 or later.')

const there = `${facts.sdk_toolpath || '/home/owner/share/tmp/sdk_tools'}/tmp/`
function install({ author, distributor }) {
  const wgt = join(folder, 'Bloom.wgt')
  writeFileSync(wgt, pack(app, author, distributor))
  tv('push', wgt, there)
  return tv('shell', '0', 'vd_appinstall', id, `${there}Bloom.wgt`).trim()
}
const installed = answer => /install completed|val\[ok\]/.test(answer)

let answer = ''
// TVs from 2023 on have to be named in a certificate from Samsung. Older ones may take the free one.
if (version < 7 || emulator) {
  answer = install(await tizen(folder, true))
  if (!installed(answer)) answer = install(await tizen(folder, false))
}
if (!emulator && (version >= 7 || (!installed(answer) && /certificate|signature/i.test(answer)))) {
  const serial = tv('shell', '0', 'getduid').trim()
  answer = install(await samsung(folder, serial, page => console.log(`Sign in to Samsung in a browser on this Mac:\n${page}`)))
}
if (!installed(answer)) stop(`The TV didn't install it:\n${answer}`)
console.log('Installed')
console.log(tv('shell', '0', 'execute', id).trim())
