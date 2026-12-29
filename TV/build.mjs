// Makes build/tv, the folder that goes on a Samsung TV: one script that TVs from 2018 on can read, and the files in app/.
import { build } from 'esbuild'
import { cpSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'

const out = new URL('build/', import.meta.url).pathname
const version = process.env.VERSION || JSON.parse(readFileSync(new URL('package.json', import.meta.url))).version
rmSync(out, { recursive: true, force: true })
mkdirSync(out, { recursive: true })
cpSync(new URL('app/', import.meta.url).pathname, out, { recursive: true })
await build({
  entryPoints: [new URL('src/main.js', import.meta.url).pathname],
  outfile: out + 'bloom.js',
  bundle: true,
  minify: true,
  format: 'iife',
  target: 'chrome56',
  loader: { '.woff2': 'file' },
  define: { VERSION: JSON.stringify(version) },
})
writeFileSync(out + 'config.xml', readFileSync(out + 'config.xml', 'utf8').replace('version="0.0.0"', `version="${version}"`))
console.log(`Bloom ${version} for Samsung TVs is in ${out}`)
