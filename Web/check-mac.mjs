// Check the shared names and server queries directly against the Swift sources before build-web.sh
// copies Web/ to the build directory. Behavior is exercised separately in the browser and unit tests.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const read = (path) => readFileSync(new URL(path, import.meta.url), 'utf8')
const mac = (path) => read('../App/' + path + '.swift')
const web = (path) => read('src/' + path)
const matches = (source, pattern) => [...source.matchAll(pattern)].map((match) => match[1])
const quoted = (source) => matches(source, /"([^"]+)"/g)
function check(label, expected, found) {
  assert.ok(expected.length && found.length, 'Could not read ' + label)
  const missing = expected.filter((entry) => !found.includes(entry))
  assert.deepEqual(missing, [], 'Missing on the web (' + label + '): ' + missing.join(', '))
  console.log('Checked ' + expected.length + ' ' + label)
}

const app = mac('UI/AppModel')
const cases = matches(app.split('enum Route:')[1].split('\n}')[0], /^\s*case (.+)$/gm)
const routes = cases.flatMap((row) => row.replace(/\([^)]*\)/g, '').split(/,\s*/))
const names = { detail: 'title', serverDownloads: 'transfers', nowPlaying: 'playing', liveTV: 'livetv' }
check('page routes', routes.map((route) => names[route] ?? route), matches(web('shell.tsx'), /case '([^']+)'\s*:/g))

const messages = matches(app.split('func handle(_ message: ServerSocket.Message)')[1], /case ("[^:]+"):/g).flatMap(quoted)
check('socket messages and commands', messages, matches(web('state/app.ts'), /(?:case |PlayCommand === )'(\w+)'/g))

const fields = matches(mac('Support/SettingsSync').split('static let all: [Setting]')[1].split('static func field')[0], /Setting\("(\w+)"/g)
const native = ['renderer', 'hardwareDecoding', 'passthrough']
const settings = fields.filter((field) => !native.includes(field))
check('shared preference keys', settings, matches(web('state/preferences.ts').split('export const usual = {')[1].split('\n}')[0], /^\s*(\w+):/gm))
check('shared settings controls', settings, matches(web('pages/settings.tsx'), /setting="(\w+)"/g))
const segments = matches(mac('Support/Preferences').split('var segmentActions:')[1].split('\n    ]')[0], /"(\w+)":/g)
check('skip options', segments, matches(web('pages/settings.tsx').split('const SEGMENTS = {')[1].split('}')[0], /(\w+):/g))

const sorts = matches(mac('API/Endpoints').split('enum SortKey:')[1].split('var title')[0], /case \w+ = "([^"]+)"/g)
check('library sort queries', sorts, matches(web('state/preferences.ts').split('export const SORTS = {')[1].split('\n}')[0], /: \['([^']+)'/g))
const library = mac('UI/LibraryPage')
const tabs = web('state/library.ts')
for (const [name, source, key] of [['music', library.split('enum MusicTab:')[1], 'MUSIC_TABS'], ['live TV', mac('UI/LiveTVPage').split('enum Tab:')[1], 'LIVE_TABS']]) {
  check(name + ' tabs', quoted(source.split('}')[0]), matches(tabs.split('const ' + key)[1].split('\n')[0], /'([^']+)'/g))
}
const search = quoted(library.split('private static let order = [')[1].split(']')[0])
const kinds = matches(web('pages/search.tsx').split('const KINDS = ')[1].split('as const')[0], /\['([^']+)',/g)
check('search groups', search, kinds)
assert.deepEqual(kinds, search, 'Search groups need the same default order')

// Check literal parts even when the surrounding route contains interpolated IDs.
// Request tests cover the method, full path and version-specific choice.
const parts = (source) => [...new Set(matches(source, /\/([A-Z][a-zA-Z0-9]*)(?=[\/'"`?]|$)/gm))]
check('Jellyfin endpoint names', parts(mac('API/Endpoints')), parts(web('api/client.ts')))
