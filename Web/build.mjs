// Makes build/web: index.html for the front of the server, and everything it loads in bloom/, under names that change with what's in them.
// With --tests it makes the tests in build/tests instead.
import { createHash } from 'node:crypto'
import { build } from 'esbuild'
import { cpSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs'
import { basename, join } from 'node:path'
import { gzipSync } from 'node:zlib'

const here = (path) => new URL(path, import.meta.url).pathname
const version = process.env.VERSION || JSON.parse(readFileSync(here('package.json'))).version
const versionOf = (library) => JSON.parse(readFileSync(here(`node_modules/${library}/package.json`))).version
// Runs beside the page and turns the server's streams into what the browser takes. It has to be a file of its own.
const worker = `hls.worker-${versionOf('hls.js')}.js`
// Decode the sound of films that a browser doesn't know. Each is only fetched for a film that has it.
const decoders = ['ac3', 'dts', 'truehd'], decoderFile = (name) => `${name}-${versionOf('@mediabunny/' + name)}.js`
const shared = {
  bundle: true,
  format: 'esm',
  jsx: 'automatic',
  jsxImportSource: 'preact',
  define: { VERSION: JSON.stringify(version), HLS_WORKER: JSON.stringify('/bloom/' + worker), DECODERS: JSON.stringify(Object.fromEntries(decoders.map((name) => [name, `/bloom/${decoderFile(name)}`]))) },
  logLevel: 'warning',
}

/** What opens books, which is only fetched for a book that needs it: the reader of PDFs with its decoders and fonts, and the one for rar and 7z. */
function copyReaders(bloom) {
  const pdf = `${bloom}pdf-${versionOf('pdfjs-dist')}/`, archive = `${bloom}archive-${versionOf('libarchive.js')}/`
  cpSync(here('node_modules/pdfjs-dist/legacy/build/pdf.worker.min.mjs'), pdf + 'worker.js')
  // The parts for browsers without WebAssembly and for scripts in PDFs aren't used.
  for (const folder of ['cmaps', 'iccs', 'standard_fonts', 'wasm']) cpSync(here(`node_modules/pdfjs-dist/${folder}/`), `${pdf}${folder}/`, { recursive: true, filter: (path) => !/fallback|quickjs/i.test(basename(path)) })
  for (const [name, as] of [['worker-bundle.js', 'worker.js'], ['libarchive.wasm', 'libarchive.wasm']]) cpSync(here('node_modules/libarchive.js/dist/' + name), archive + as)
}

/** The files that a script can't begin without, besides itself. */
function partsOf({ outputs }, start) {
  const parts = new Set(), add = (path) => { for (const one of outputs[path].imports) if (one.kind === 'import-statement' && !one.external && !parts.has(one.path)) { parts.add(one.path); add(one.path) } }
  add(Object.keys(outputs).find((path) => basename(path).startsWith(start) && path.endsWith('.js')))
  return [...parts].map((path) => basename(path))
}

/** The web server sends these as they are, so they're packed once and as small as they get. */
function pack(folder) {
  for (const one of readdirSync(folder, { withFileTypes: true, recursive: true })) if (one.isFile() && /\.(js|css|html|wasm|webmanifest|bcmap|icc)$/.test(one.name)) {
    const path = join(one.parentPath, one.name), data = readFileSync(path), packed = gzipSync(data, { level: 9 })
    if (packed.length < data.length * .9) writeFileSync(path + '.gz', packed)
  }
}

export async function buildApp({ minify = true } = {}) {
  const out = here('build/web/')
  rmSync(out, { recursive: true, force: true })
  mkdirSync(out + 'bloom', { recursive: true })
  const files = [], named = (start, end) => files.find((name) => name.startsWith(start) && name.endsWith(end))
  const make = async (entryPoints, more = {}) => {
    const { metafile } = await build({
      ...shared,
      ...more,
      entryPoints,
      outdir: out + 'bloom',
      minify,
      sourcemap: minify ? false : 'inline',
      metafile: true,
      target: ['chrome100', 'safari15.4', 'firefox110'],
      entryNames: '[name]-[hash]',
      chunkNames: '[name]-[hash]',
      assetNames: '[name]-[hash]',
      publicPath: '/bloom',
      loader: { '.woff2': 'file', '.wasm': 'file' },
    })
    files.push(...Object.keys(metafile.outputs).map((path) => basename(path)))
    return metafile
  }
  // Draws styled subtitles beside the page, so it's a file of its own as well. libass and the font for files without one come along.
  await make({ 'ass.worker': here('src/player/ass.worker.ts') })
  await make({ 'film.worker': here('src/player/film.worker.ts') })
  await make({ 'download.worker': here('src/state/download.worker.ts') }, { splitting: true })
  const metafile = await make({ bloom: here('src/main.tsx') }, { splitting: true, define: { ...shared.define, DOWNLOAD_WORKER: JSON.stringify('/bloom/' + named('download.worker-', '.js')), ASS_WORKER: JSON.stringify('/bloom/' + named('ass.worker-', '.js')), FILM_WORKER: JSON.stringify('/bloom/' + named('film.worker-', '.js')) } })
  for (const name of decoders) cpSync(here(`node_modules/@mediabunny/${name}/dist/bundles/mediabunny-${name}.worker.js`), out + 'bloom/' + decoderFile(name))
  cpSync(here('node_modules/hls.js/dist/hls.worker.js'), out + 'bloom/' + worker)
  copyReaders(out + 'bloom/')
  // What index.html and the manifest ask for by a name that stays the same.
  cpSync(here('app/static/'), out + 'bloom/', { recursive: true })
  for (const name of ['front.js', 'native.js']) cpSync(here('server/' + name), out + 'bloom/' + name)
  const page = readFileSync(here('app/index.html'), 'utf8')
    .replaceAll('BLOOM.js', named('bloom-', '.js')).replaceAll('BLOOM.css', named('bloom-', '.css')).replaceAll('FONT.woff2', named('InstrumentSans-', '.woff2'))
    // Without this the browser only learns of the other parts once it has read the first one.
    .replace('</head>', partsOf(metafile, 'bloom-').map((name) => `<link rel="modulepreload" href="/bloom/${name}">\n`).join('') + '</head>')
  writeFileSync(out + 'index.html', page)
  const assets = readdirSync(out + 'bloom', { recursive: true, withFileTypes: true })
    .filter((entry) => entry.isFile() && entry.name !== 'native.js' && !entry.name.endsWith('.txt'))
    .map((entry) => join(entry.parentPath, entry.name).slice(out.length - 1))
  const revision = createHash('sha256').update(page).update(JSON.stringify(assets)).update(readFileSync(here('server/front.js'))).digest('hex')
  writeFileSync(out + 'bloom/offline.js', readFileSync(here('server/offline.js'), 'utf8')
    .replace('BLOOM_VERSION', revision).replace('BLOOM_ENTRY', named('bloom-', '.js')).replace('BLOOM_FILES', JSON.stringify(assets)))
  if (minify) pack(out)
  return { out, version, metafile }
}

async function buildTests() {
  const out = here('build/tests/')
  rmSync(out, { recursive: true, force: true })
  const tests = readdirSync(here('tests/')).filter((name) => /\.test\.tsx?$/.test(name))
  await build({ ...shared, entryPoints: tests.map((name) => here('tests/' + name)), outdir: out, platform: 'node', packages: 'bundle', target: 'node22', loader: { '.woff2': 'empty', '.css': 'empty', '.wasm': 'empty' } })
}

if (process.argv[1] === here('build.mjs')) {
  if (process.argv.includes('--tests')) await buildTests()
  else { const { out } = await buildApp(); console.log(`Bloom ${version} for the web is in ${out}`) }
}
