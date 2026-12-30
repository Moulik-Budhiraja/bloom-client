import assert from 'node:assert/strict'
import { createHash, createVerify, X509Certificate } from 'node:crypto'
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { unzipSync } from 'fflate'
import forge from 'node-forge'
import { identity, pack } from './sign.js'

const { pki, pkcs12, asn1 } = forge
const folder = mkdtempSync(join(tmpdir(), 'bloom-sign-'))
test.after(() => rmSync(folder, { recursive: true }))

const issue = (name, issuer, keys = pki.rsa.generateKeyPair(1024)) => {
  const cert = pki.createCertificate()
  cert.publicKey = keys.publicKey
  cert.serialNumber = '01'
  cert.validity.notAfter = new Date(Date.now() + 86_400_000)
  cert.setSubject([{ name: 'commonName', value: name }])
  cert.setIssuer([{ name: 'commonName', value: issuer ? issuer.name : name }])
  cert.sign(issuer ? issuer.keys.privateKey : keys.privateKey, forge.md.sha256.create())
  return { name, keys, cert }
}
const signer = name => {
  const ca = issue(`${name} CA`), own = issue(name, ca), file = join(folder, `${name}.p12`)
  // The issuer first, because the signer's own certificate has to be found by its key.
  writeFileSync(file, Buffer.from(asn1.toDer(pkcs12.toPkcs12Asn1(own.keys.privateKey, [ca.cert, own.cert], 'secret', { algorithm: '3des' })).getBytes(), 'binary'))
  return identity(file, 'secret')
}
const app = join(folder, 'app')
mkdirSync(join(app, 'fonts'), { recursive: true })
writeFileSync(join(app, 'index.html'), '<p>Bloom</p>')
writeFileSync(join(app, 'fonts/a b.woff'), 'font')

const text = data => new TextDecoder().decode(data)
const digests = xml => Object.fromEntries([...xml.matchAll(/<Reference URI="([^"]*)">.*?<DigestValue>([^<]*)</g)].map(m => [decodeURIComponent(m[1]), m[2]]))

test('a package carries every file with both signatures, the way TVs check them', () => {
  const files = unzipSync(pack(app, signer('Author'), signer('Distributor')))
  assert.deepEqual(Object.keys(files).sort(), ['author-signature.xml', 'fonts/a b.woff', 'index.html', 'signature1.xml'])
  for (const [name, by, covers, properties] of [
    // The last ones are the values Samsung's own tools write for these two roles.
    ['author-signature.xml', 'Author', ['fonts/a b.woff', 'index.html'], 'lpo8tUDs054eLlBQXiDPVDVKfw30ZZdtkRs1jd7H5K8='],
    ['signature1.xml', 'Distributor', ['author-signature.xml', 'fonts/a b.woff', 'index.html'], 'u/jU3U4Zm5ihTMSjKGlGYbWzDfRkGphPPHx3gJIYEJ4='],
  ]) {
    const xml = text(files[name]), found = digests(xml)
    assert.equal(found['#prop'], properties)
    delete found['#prop']
    assert.deepEqual(found, Object.fromEntries(covers.map(f => [f, createHash('sha256').update(files[f]).digest('base64')])))
    const chain = [...xml.matchAll(/<X509Certificate>([^<]*)</g)].map(m => m[1])
    assert.equal(chain.length, 2)
    for (const value of chain) assert.match(value, /^\n(?:[A-Za-z0-9+/=]{1,64}\n)+$/)
    const cert = new X509Certificate(Buffer.from(chain[0], 'base64'))
    assert.equal(cert.subject, `CN=${by}`)
    const signed = xml.match(/<SignedInfo>.*<\/SignedInfo>/s)[0].replace('<SignedInfo>', '<SignedInfo xmlns="http://www.w3.org/2000/09/xmldsig#">')
    assert.ok(createVerify('RSA-SHA256').update(signed).verify(cert.publicKey, xml.match(/<SignatureValue>([^<]*)</)[1], 'base64'))
  }
})
