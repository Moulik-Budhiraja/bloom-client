// Makes build/web: index.html for the front of the server, and everything it loads in bloom/, under names that change with what's in them.
// With --tests it makes the tests in build/tests instead.
import { build } from 'esbuild'
import { cpSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs'
import { basename, join } from 'node:path'
import { gzipSync } from 'node:zlib'

const here = (path) => new URL(path, import.meta.url).pathname
const version = process.env.VERSION || JSON.parse(readFileSync(here('package.json'))).version
const versionOf = (library) => JSON.parse(readFileSync(here(`node_modules/${library}/package.json`))).version
// Runs beside the page and turns the server's streams into what the browser takes. It has to be a file of its own.
const worker = `hls.worker-${versionOf('hls.js')}.js`
const shared = {
  bundle: true,
  format: 'esm',
  jsx: 'automatic',
  jsxImportSource: 'preact',
  define: { VERSION: JSON.stringify(version), HLS_WORKER: JSON.stringify('/bloom/' + worker) },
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
  const metafile = await make({ bloom: here('src/main.tsx') }, { splitting: true, define: { ...shared.define, ASS_WORKER: JSON.stringify('/bloom/' + named('ass.worker-', '.js')) } })
  cpSync(here('node_modules/hls.js/dist/hls.worker.js'), out + 'bloom/' + worker)
  copyReaders(out + 'bloom/')
  // What index.html and the manifest ask for by a name that stays the same.
  cpSync(here('app/static/'), out + 'bloom/', { recursive: true })
  for (const name of ['front.js', 'native.js']) cpSync(here('server/' + name), out + 'bloom/' + name)
  const page = readFileSync(here('app/index.html'), 'utf8')
    .replaceAll('BLOOM.js', named('bloom-', '.js')).replaceAll('BLOOM.css', named('bloom-', '.css')).replaceAll('FONT.woff2', named('InstrumentSans-', '.woff2'))
  writeFileSync(out + 'index.html', page)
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
