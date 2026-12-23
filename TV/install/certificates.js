// The certificates an app is signed with. TVs from before 2023 take one made here. Newer ones only take
// certificates from Samsung that name the TV, which needs a free Samsung account.
// They're kept, because a TV only updates an app when the same author signed it.
import { randomBytes } from 'node:crypto'
import { existsSync, readFileSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:http'
import { join } from 'node:path'
import forge from 'node-forge'
import { identity } from './sign.js'
import { tool } from './tools.js'

const { pki, pkcs12, asn1 } = forge
const here = new URL('samsung/', import.meta.url).pathname
const write = (file, data) => writeFileSync(file, data, { mode: 0o600 })

function password(folder) {
  const file = join(folder, 'password')
  if (!existsSync(file)) write(file, randomBytes(18).toString('hex'))
  return readFileSync(file, 'utf8')
}

const save = (file, key, certs, password) =>
  write(file, Buffer.from(asn1.toDer(pkcs12.toPkcs12Asn1(key, certs, password, { algorithm: '3des' })).getBytes(), 'binary'))

/// An author made here, and the distributor every developer shares. `current` picks the one Tizen has used since 2022.
export async function tizen(folder, current) {
  const certificates = join(await tool(folder, 'certificate-generator'), 'certificate-generator/certificates')
  const file = join(folder, 'author.p12')
  if (!existsSync(file)) {
    const developer = join(certificates, 'developer')
    const ca = pki.certificateFromPem(readFileSync(join(developer, 'tizen-developer-ca.cer'), 'utf8'))
    const caKey = pki.decryptRsaPrivateKey(
      readFileSync(join(developer, 'tizen-developer-ca-privatekey.pem'), 'utf8'),
      readFileSync(join(developer, 'conf.ini'), 'utf8').split('=')[1].trim())
    const keys = pki.rsa.generateKeyPair(2048)
    const cert = pki.createCertificate()
    cert.publicKey = keys.publicKey
    cert.serialNumber = '01' + randomBytes(8).toString('hex')
    cert.validity.notBefore = new Date(Date.now() - 86_400_000)
    cert.validity.notAfter = new Date(Date.now() + 3650 * 86_400_000)
    cert.setSubject([{ name: 'commonName', value: 'Bloom' }])
    cert.setIssuer(ca.subject.attributes)
    cert.setExtensions([
      { name: 'basicConstraints', cA: true },
      { name: 'keyUsage', digitalSignature: true, nonRepudiation: true, keyCertSign: true },
      { name: 'extKeyUsage', codeSigning: true },
    ])
    cert.sign(caKey, forge.md.sha256.create())
    save(file, keys.privateKey, [cert, ca], password(folder))
  }
  return {
    author: identity(file, password(folder)),
    distributor: identity(
      join(certificates, `distributor/sdk-public/tizen-distributor-signer${current ? '-new' : ''}.p12`), 'tizenpkcs12passfordsigner'),
  }
}

const port = 4794
const page =
  'https://account.samsung.com/mobile/account/check.do?serviceID=v285zxnl3h&actionID=StartOAuth2&accessToken=Y' +
  `&redirect_uri=http://localhost:${port}/signin/callback`

/// Samsung's page sends the account back to this Mac once someone has signed in.
export const signIn = tell =>
  new Promise(resolve => {
    const server = createServer((request, response) => {
      let body = ''
      request.on('data', d => (body += d))
      request.on('end', () => {
        const code = new URLSearchParams(body || request.url.split('?')[1]).get('code')
        if (!code) return response.writeHead(404).end()
        const { access_token, userId, inputEmailID } = JSON.parse(code)
        response.writeHead(200, { 'Content-Type': 'text/html', Connection: 'close' }).end('<h1>Signed in. You can close this page.</h1>')
        server.close()
        resolve({ token: access_token, user: userId, email: inputEmailID })
      })
    })
    server.listen(port, '127.0.0.1', () => tell(page))
  })

async function ask(what, request, { token, user }, more = {}) {
  const form = new FormData()
  for (const [k, v] of Object.entries({ access_token: token, user_id: user, platform: 'VD', ...more })) form.append(k, v)
  form.append('csr', new Blob([request]), `${what}.csr`)
  const answer = await fetch(`https://svdca.samsungqbe.com/apis/v3/${what}s`, { method: 'POST', body: form })
  const text = await answer.text()
  if (!answer.ok || !text.includes('BEGIN CERTIFICATE')) throw new Error(`Samsung refused the ${what} certificate (${answer.status}): ${text}`)
  return pki.certificateFromPem(text)
}

function request(keys, subject, names) {
  const csr = pki.createCertificationRequest()
  csr.publicKey = keys.publicKey
  csr.setSubject(subject)
  if (names) csr.setAttributes([{
    name: 'extensionRequest',
    extensions: [{ name: 'subjectAltName', altNames: names.map(value => ({ type: 6, value })) }],
  }])
  csr.sign(keys.privateKey, forge.md.sha512.create())
  return pki.certificationRequestToPem(csr)
}

/// `tv` is the TV's own ID, which the distributor certificate has to name.
export async function samsung(folder, tv, tell) {
  const own = file => join(folder, `samsung-${file}`)
  const ca = file => pki.certificateFromPem(readFileSync(here + file, 'utf8'))
  const tvs = existsSync(own('tvs.json')) ? JSON.parse(readFileSync(own('tvs.json'))) : []
  if (!existsSync(own('author.p12')) || !tvs.includes(tv)) {
    const account = await signIn(tell)
    if (!existsSync(own('author.p12'))) {
      const keys = pki.rsa.generateKeyPair(2048)
      const cert = await ask('author', request(keys, [{ name: 'commonName', value: 'Bloom' }]), account)
      save(own('author.p12'), keys.privateKey, [cert, ca('author-ca.cer')], password(folder))
    }
    const all = [...new Set([...tvs, tv])]
    const keys = pki.rsa.generateKeyPair(2048)
    const subject = [{ name: 'commonName', value: 'TizenSDK' }, { name: 'emailAddress', value: account.email }]
    const names = ['URN:tizen:packageid=', ...all.map(t => `URN:tizen:deviceid=${t}`)]
    const cert = await ask('distributor', request(keys, subject, names), account, { privilege_level: 'Public', developer_type: 'Individual' })
    save(own('distributor.p12'), keys.privateKey, [cert, ca('public-ca.cer')], password(folder))
    write(own('tvs.json'), JSON.stringify(all))
  }
  return { author: identity(own('author.p12'), password(folder)), distributor: identity(own('distributor.p12'), password(folder)) }
}
