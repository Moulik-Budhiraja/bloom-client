import { useEffect, useLayoutEffect, useMemo, useRef, useState } from 'preact/hooks'
import { ServerError } from '../api/client'
import type { AuthResult, User } from '../api/types'
import { accountKey, accountName, accounts, add, canReturn, checking, expired, hosted, locked, open, showSignIn, signOut, unlock, type Account } from '../state/accounts'
import { sameId } from '../state/remote'
import { address, findServer, guestAt, type Server } from '../state/servers'
import { leaveSignIn } from '../state/app'
import { useItemMenu } from '../ui/card'
import { openAt } from '../ui/menu'
import { Avatar, Field, IconButton, PageTitle, RowTitle, SolidButton, Spinner, TextOption } from '../ui/pieces'

const isAway = (error: unknown) => error instanceof ServerError && error.kind === 'unreachable'

export function SignInPage() {
  const again = expired.value
  const [site, setSite] = useState<Server | null>(null), [choosing, choose] = useState(false)
  if (checking.value) return <main class="sign-in locked"><div><Spinner /></div></main>
  const reenter = again?.addresses?.[0]
  const here = site ?? (reenter ? { base: reenter, info: again!.info! } : { base: '', info: hosted.value })
  if (choosing) return <ChooseServer cancel={() => choose(false)} connect={(found) => { setSite(found); choose(false) }} />
  return <Credentials key={here.base} site={here} changeServer={() => { expired.value = null; choose(true) }} />
}

function ChooseServer({ cancel, connect }: { cancel: () => void; connect: (site: Server) => void }) {
  const [input, setInput] = useState(''), [isBusy, setBusy] = useState(false), [failure, setFailure] = useState('')
  const attempt = useRef(0)
  useLayoutEffect(() => () => { attempt.current++ }, [])
  const enter = async (text: string) => {
    const mine = ++attempt.current
    setBusy(true)
    setFailure('')
    try {
      const found = await findServer(address(text))
      if (attempt.current === mine) connect(found)
    } catch (error) {
      if (attempt.current === mine) {
        setFailure(isAway(error) ? "Can't connect. Check the address and that this server allows Bloom in your browser." : (error as Error).message)
        setBusy(false)
      }
    }
  }
  const saved = new Map([[location.origin, hosted.value.ServerName ?? location.host]])
  for (const one of accounts.value) {
    const base = one.addresses?.[0]
    if (base) saved.set(base, one.info?.ServerName ?? new URL(base).host)
  }
  return <div class="scroll">
    <div class="top"><div class="bar"><IconButton icon="back" label="Back" size={26} class="leave" onClick={cancel} /></div></div>
    <main class="sign-in"><div>
      <section class="accounts"><RowTitle text="Servers" />{[...saved].map(([url, name]) => <button type="button" key={url} onClick={() => enter(url)}>{name} · {url}</button>)}</section>
      <PageTitle text="Add another server" />
      <form onSubmit={(event) => { event.preventDefault(); if (!isBusy) enter(input) }}>
        <Field value={input} onInput={setInput} placeholder="Address" isFocused />
        <div class="answers"><SolidButton title="Connect" type="submit" isDisabled={!input.trim() || isBusy} />{isBusy && <Spinner />}</div>
      </form>
      {failure && <p class="failure appears" role="alert">{failure}</p>}
    </div></main>
  </div>
}

function Credentials({ site, changeServer }: { site: Server; changeServer: () => void }) {
  const guest = useMemo(() => guestAt(site.base), [site.base])
  const again = expired.value, [users, setUsers] = useState<User[]>([]), [canQuickConnect, setCanQuickConnect] = useState(false), [disclaimer, setDisclaimer] = useState('')
  const [name, setName] = useState(again?.userName ?? ''), [password, setPassword] = useState(''), [chosen, setChosen] = useState<User | null>(null)
  const [code, setCode] = useState<string | null>(null), [isBusy, setBusy] = useState(false), [failure, setFailure] = useState<string | null>(null)
  const secret = useRef<HTMLInputElement>(null), quick = useRef(0), others = accounts.value.filter((one) => accountKey(one) !== accountKey(again))

  useLayoutEffect(() => () => { quick.current++ }, [])
  useEffect(() => {
    let timer = 0, isOver = false, said: string | null = null
    const look = () => {
      guest.publicUsers().then((found) => {
        setUsers(found)
        if (again) setChosen(found.find((one) => one.Id === again.userId) ?? null)
        setFailure((shown) => (shown === said ? null : shown))
      }, (error) => {
        setFailure(said = error.message)
        // It may only be starting, and there's nothing else here that would find out when it's back.
        if (isAway(error) && !isOver) timer = window.setTimeout(look, 3000)
      })
      guest.quickConnectEnabled().then(setCanQuickConnect)
      guest.branding().then((found) => setDisclaimer(found.LoginDisclaimer ?? ''), () => {})
    }
    look()
    if (again) secret.current?.focus()
    return () => { isOver = true; clearTimeout(timer) }
  }, [])

  const back = () => {
    quick.current++
    setBusy(false)
    setFailure(null)
    if (code) return setCode(null)
    if (chosen && !again) return setChosen(null)
    // With nobody to go back to, it's the page that anyone can sign in on.
    if (canReturn.value) return leaveSignIn()
    if (again) expired.value = null
    else changeServer()
  }
  const finish = (result: AuthResult, mine: number) => { if (quick.current === mine) add(result, site.base ? site : undefined) }
  const check = async () => {
    if (site.base && !sameId((await guest.publicInfo()).Id, site.info.Id)) throw new Error("That's a different server.")
  }
  const signIn = async (who: string, words: string) => {
    if (!who || isBusy) return
    setFailure(null)
    setBusy(true)
    const mine = ++quick.current
    try {
      await check()
      if (quick.current === mine) finish(await guest.signIn(who, words), mine)
    } catch (error) {
      if (quick.current !== mine) return
      setFailure(error instanceof ServerError && error.kind === 'unauthorized' ? "That name and password don't match." : (error as Error).message)
      setBusy(false)
      secret.current?.select()
    }
  }
  const choose = (user: User) => {
    setFailure(null)
    if (user.HasPassword === false) return signIn(user.Name ?? '', '')
    setChosen(user)
    setPassword('')
    requestAnimationFrame(() => secret.current?.focus())
  }
  const quickConnect = async () => {
    const mine = ++quick.current
    setFailure(null)
    try {
      await check()
      if (mine !== quick.current) return
      const start = await guest.startQuickConnect()
      if (mine !== quick.current) return
      if (!start.Secret || !start.Code) throw new Error()
      setCode(start.Code)
      while (mine === quick.current) {
        await new Promise((resolve) => setTimeout(resolve, 2000))
        if (mine !== quick.current) return
        try {
          const { Authenticated } = await guest.quickConnectState(start.Secret)
          if (mine === quick.current && Authenticated) return finish(await guest.signInWithSecret(start.Secret), mine)
        } catch (error) {
          // The code still holds after a moment without a connection.
          if (!isAway(error)) throw error
        }
      }
    } catch { if (mine === quick.current) { setCode(null); setFailure("Quick Connect didn't finish. Try again.") } }
  }

  return (
    <div class="scroll">
      {(code || chosen || again || canReturn.value || site.base) && <div class="top"><div class="bar"><IconButton icon="back" label="Back" size={26} class="leave" onClick={back} /></div></div>}
      <main class="sign-in">
        <div>
          {code ? (
            <>
              <PageTitle text="Quick Connect" />
              <p class="explains">Enter this code in Jellyfin on a device where you're already signed in.</p>
              <div class="code selectable">{code}</div>
              <Spinner />
            </>
          ) : (
            <>
              {others.length > 0 && (again || !chosen) && <section class="accounts"><RowTitle text="Accounts" />{others.map((account) => <AccountName key={accountKey(account)} account={account} showServer={!!site.base} />)}</section>}
              <PageTitle text={site.info.ServerName ?? 'Sign in'} />
              {site.base && <p class="explains" style={{ overflowWrap: 'anywhere', maxWidth: '100%', marginBottom: 22 }}>{site.base}</p>}
              {users.length > 0 && !chosen && <div class="people">{users.map((user) => <button type="button" key={user.Id} onClick={() => choose(user)}><Avatar from={guest} name={user.Name ?? ''} user={user} size={92} /><span>{user.Name}</span></button>)}</div>}
              <form onSubmit={(event) => { event.preventDefault(); if (!chosen && !password && document.activeElement !== secret.current) return secret.current?.focus(); signIn(chosen?.Name ?? name, password) }}>
                {chosen ? <><div class="chosen-name">{chosen.Name}</div><input type="hidden" name="username" autocomplete="username" value={chosen.Name} /></> : <Field value={name} onInput={setName} placeholder="Name" name="username" complete={site.base ? 'off' : 'username'} isFocused={!again && !others.length} />}
                <Field value={password} onInput={setPassword} placeholder="Password" name="password" complete={site.base ? 'off' : 'current-password'} isSecret reference={secret} />
                <div class="answers" style={{ flexWrap: 'wrap' }}>
                  <SolidButton title="Sign in" type="submit" isDisabled={!(chosen?.Name ?? name) || isBusy} />
                  {canQuickConnect && <TextOption title="Use Quick Connect" onClick={quickConnect} isDisabled={isBusy} />}
                  {!chosen && <TextOption title="Change server" onClick={changeServer} />}
                  {isBusy && <Spinner />}
                </div>
              </form>
              {disclaimer && <p class="small">{disclaimer}</p>}
            </>
          )}
          {failure && <p class="failure appears" role="alert">{failure}</p>}
        </div>
      </main>
    </div>
  )
}

function AccountName({ account, showServer }: { account: Account; showServer: boolean }) {
  const { swallow, ...holds } = useItemMenu((x, y) => openAt(x, y, [{ entries: [{ title: 'Remove', run: () => signOut(account) }] }], account.userName))
  return <button type="button" {...holds} onClick={() => { if (!swallow()) open(account) }}>{accountName(account, showServer)}</button>
}

/** Stands between a locked account and its library. */
export function PasscodePage() {
  const account = locked.value!, [text, setText] = useState(''), [failed, setFailed] = useState(false), [isBusy, setBusy] = useState(false), field = useRef<HTMLInputElement>(null)
  const submit = async () => {
    if (!text || isBusy) return
    setBusy(true)
    const isRight = await unlock(text)
    if (isRight) return
    setBusy(false); setFailed(true); setText('')
    field.current?.focus()
  }
  return (
    <main class="sign-in locked">
      <div>
        <Avatar name={account.userName} size={104} />
        <h1 class="row-title">{accountName(account)}</h1>
        <form onSubmit={(event) => { event.preventDefault(); submit() }}><Field value={text} onInput={setText} placeholder="Passcode" isSecret isFocused reference={field} /></form>
        <p class="problem" role="alert">{failed ? "That isn't the passcode." : ''}</p>
        <TextOption title="Use another account" onClick={showSignIn} />
      </div>
    </main>
  )
}
