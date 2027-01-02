// Turns the built app into a .wgt that a TV accepts. It's a zip with two signatures in it: the author's and the distributor's.
import { createHash, createSign } from 'node:crypto'
import { readdirSync, readFileSync } from 'node:fs'
import { join, relative } from 'node:path'
import { zipSync } from 'fflate'
import forge from 'node-forge'

const ns = 'http://www.w3.org/2000/09/xmldsig#'
const sha256 = data => createHash('sha256').update(data).digest('base64')
const list = dir =>
  readdirSync(dir, { withFileTypes: true }).flatMap(f => (f.isDirectory() ? list(join(dir, f.name)) : [join(dir, f.name)]))

/// The private key and certificates in a .p12 file, the signer's own certificate first.
export function identity(file, password) {
  const p12 = forge.pkcs12.pkcs12FromAsn1(forge.asn1.fromDer(readFileSync(file).toString('binary')), password)
  const bags = p12.safeContents.flatMap(c => c.safeBags)
  const key = bags.find(b => b.key).key
  const certs = bags.filter(b => b.cert).map(b => b.cert)
  const own = certs.find(c => c.publicKey.n.equals(key.n))
  return {
    key: forge.pki.privateKeyToPem(key),
    // Tizen 9 rejects long, unbroken certificate lines in the widget signatures.
    certs: [own, ...certs.filter(c => c != own)].map(c =>
      '\n' + forge.util.encode64(forge.asn1.toDer(forge.pki.certificateToAsn1(c)).getBytes(), 64).replace(/\r/g, '') + '\n'),
  }
}

// Every piece is written the way XML canonicalization would leave it, so it can be hashed as it is.
function signature(files, id, role, { key, certs }) {
  const target = `Target="#${id}"`
  const properties = open =>
    `${open}<SignatureProperties xmlns:dsp="http://www.w3.org/2009/xmldsig-properties">` +
    `<SignatureProperty Id="profile" ${target}><dsp:Profile URI="http://www.w3.org/ns/widgets-digsig#profile"></dsp:Profile></SignatureProperty>` +
    `<SignatureProperty Id="role" ${target}><dsp:Role URI="http://www.w3.org/ns/widgets-digsig#role-${role}"></dsp:Role></SignatureProperty>` +
    `<SignatureProperty Id="identifier" ${target}><dsp:Identifier></dsp:Identifier></SignatureProperty></SignatureProperties></Object>`
  const reference = (uri, digest, transforms = '') =>
    `<Reference URI="${uri}">${transforms}<DigestMethod Algorithm="http://www.w3.org/2001/04/xmlenc#sha256"></DigestMethod>` +
    `<DigestValue>${digest}</DigestValue></Reference>`
  const signed = open =>
    `${open}<CanonicalizationMethod Algorithm="http://www.w3.org/2001/10/xml-exc-c14n#"></CanonicalizationMethod>` +
    '<SignatureMethod Algorithm="http://www.w3.org/2001/04/xmldsig-more#rsa-sha256"></SignatureMethod>' +
    Object.keys(files).sort().map(f => reference(encodeURIComponent(f), sha256(files[f]))).join('') +
    reference('#prop', sha256(properties(`<Object xmlns="${ns}" Id="prop">`)),
      '<Transforms><Transform Algorithm="http://www.w3.org/2006/12/xml-c14n11"></Transform></Transforms>') +
    '</SignedInfo>'
  const value = createSign('RSA-SHA256').update(signed(`<SignedInfo xmlns="${ns}">`)).sign(key, 'base64')
  return (
    `<Signature xmlns="${ns}" Id="${id}">${signed('<SignedInfo>')}<SignatureValue>${value}</SignatureValue>` +
    `<KeyInfo><X509Data>${certs.map(c => `<X509Certificate>${c}</X509Certificate>`).join('')}</X509Data></KeyInfo>` +
    `${properties('<Object Id="prop">')}</Signature>`
  )
}

export function pack(app, author, distributor) {
  const files = Object.fromEntries(list(app).map(f => [relative(app, f), new Uint8Array(readFileSync(f))]))
  const text = new TextEncoder()
  files['author-signature.xml'] = text.encode(signature(files, 'AuthorSignature', 'author', author))
  files['signature1.xml'] = text.encode(signature(files, 'DistributorSignature', 'distributor', distributor))
  return zipSync(files)
}
