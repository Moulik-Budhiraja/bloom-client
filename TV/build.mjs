// Makes the folder that goes on a TV. `node build.mjs lg` and `node build.mjs android` make the ones for LG's TVs and for the Android app, and without a name it's Samsung's.
import { build } from 'esbuild'
import { copyFileSync, cpSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'

const at = (path) => new URL(path, import.meta.url).pathname
const make = process.argv[2] || 'samsung', name = { samsung: 'Samsung', lg: 'LG', android: 'Android' }[make]
if (!name) throw new Error(`There's no build for ${make}. It's samsung, lg or android.`)
const out = at(make === 'samsung' ? 'build/' : `build-${make}/`)
const version = process.env.VERSION || JSON.parse(readFileSync(at('package.json'))).version
rmSync(out, { recursive: true, force: true })
mkdirSync(out, { recursive: true })
cpSync(at('app/'), out, { recursive: true })
const script = (source, name, define = {}) => build({
  entryPoints: [at('src/' + source + '.js')],
  outfile: out + name + '.js',
  bundle: true,
  minify: true,
  format: 'iife',
  // LG's sets from 2018 and 2019 have the oldest browser of all.
  target: make === 'lg' ? 'chrome53' : 'chrome56',
  loader: { '.woff2': 'file' },
  define: { VERSION: JSON.stringify(version), ...define },
})
await script('main', 'bloom')

// Load the bigger book readers only for files that need them. A worker on a TV running from
// file:/// can't fetch another file from the package, so it takes its own copy of libarchive.
const dependency = (path, encoding = 'utf8') => readFileSync(at('node_modules/' + path), encoding)
const worker = dependency('libarchive.js/dist/worker-bundle.js')
const wasm = 'new URL("libarchive.wasm",import.meta.url).href'
if (!worker.includes(wasm)) throw new Error('The libarchive worker has changed where it loads its wasm file.')
await script('viewerArchive', 'viewerArchive', {
  ARCHIVE_WORKER: JSON.stringify(worker.replace(wasm, JSON.stringify('data:application/wasm;base64,' + dependency('libarchive.js/dist/libarchive.wasm', 'base64')))),
})
await script('viewerPDF', 'viewerPDF')
const notices = ['fflate/LICENSE', 'libarchive.js/LICENSE', 'comlink/LICENSE', '@hyzyla/pdfium/LICENSE.md', '@hyzyla/pdfium/THIRD_PARTY_NOTICES.md']
const qr = dependency('qrcode-generator/dist/qrcode.mjs').split('// qrcode\n')[0].trim()
writeFileSync(out + 'LICENSES.txt', [qr, ...notices.map((path) => path + '\n\n' + dependency(path))].join('\n\n'))
const change = (file, from, to) => {
  const words = readFileSync(out + file, 'utf8')
  if (!words.includes(from)) throw new Error(`${file} has no ${from}`)
  writeFileSync(out + file, words.replace(from, to))
}
if (make === 'samsung') change('config.xml', 'version="0.0.0"', `version="${version}"`)
else {
  // Only Samsung's TVs have these.
  rmSync(out + 'config.xml')
  change('index.html', '<object id="plane" type="application/avplayer"></object>\n', '')
  change('index.html', '<!-- The TV\'s player and the like, which the first screen does without. -->\n<script src="$WEBAPIS/webapis/webapis.js"></script>\n', '')
}
if (make === 'lg') {
  for (const file of ['appinfo.json', 'icon.png', 'largeIcon.png']) copyFileSync(at(`lg/${file}`), out + file)
  change('appinfo.json', '"version": "0.0.0"', `"version": "${version}"`)
}
console.log(`Bloom ${version} for ${name} TVs is in ${out}`)
