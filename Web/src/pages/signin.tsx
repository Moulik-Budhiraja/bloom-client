import { useEffect, useRef, useState } from 'preact/hooks'
import { Client, ServerError } from '../api/client'
import type { AuthResult, User } from '../api/types'
import { accounts, add, canReturn, expired, locked, open, server, showSignIn, signOut, unlock, type Account } from '../state/accounts'
import { leaveSignIn } from '../state/app'
import { useItemMenu } from '../ui/card'
import { openAt } from '../ui/menu'
import { Avatar, Field, IconButton, PageTitle, RowTitle, SolidButton, Spinner, TextOption } from '../ui/pieces'

const isAway = (error: unknown) => error instanceof ServerError && error.kind === 'unreachable'

export function SignInPage() {
  const again = expired.value, [users, setUsers] = useState<User[]>([]), [canQuickConnect, setCanQuickConnect] = useState(false), [disclaimer, setDisclaimer] = useState('')
  const [name, setName] = useState(again?.userName ?? ''), [password, setPassword] = useState(''), [chosen, setChosen] = useState<User | null>(null)
  const [code, setCode] = useState<string | null>(null), [isBusy, setBusy] = useState(false), [failure, setFailure] = useState<string | null>(null)
  const secret = useRef<HTMLInputElement>(null), quick = useRef(0), others = accounts.value.filter((one) => one.userId !== again?.userId)

  useEffect(() => {
    const guest = new Client()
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
    return () => { isOver = true; clearTimeout(timer); quick.current++ }
  }, [])

  const back = () => {
    quick.current++
    setFailure(null)
    if (code) return setCode(null)
    if (chosen && !again) return setChosen(null)
    // With nobody to go back to, it's the page that anyone can sign in on.
    if (canReturn.value) leaveSignIn(); else expired.value = null
  }
  const finish = (result: AuthResult) => add(result)
  const signIn = async (who: string, words: string) => {
    if (!who || isBusy) return
    setFailure(null)
    setBusy(true)
    try { finish(await new Client().signIn(who, words)) } catch (error) {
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
    const mine = ++quick.current, guest = new Client()
    setFailure(null)
    try {
      const start = await guest.startQuickConnect()
      if (!start.Secret || !start.Code) throw new Error()
      setCode(start.Code)
      while (mine === quick.current) {
        await new Promise((resolve) => setTimeout(resolve, 2000))
        if (mine !== quick.current) return
        try {
          const { Authenticated } = await guest.quickConnectState(start.Secret)
          if (mine === quick.current && Authenticated) return finish(await guest.signInWithSecret(start.Secret))
        } catch (error) {
          // The code still holds after a moment without a connection.
          if (!isAway(error)) throw error
        }
      }
    } catch { if (mine === quick.current) { setCode(null); setFailure("Quick Connect didn't finish. Try again.") } }
  }

  return (
    <div class="scroll">
      {(code || chosen || again || canReturn.value) && <div class="top"><div class="bar"><IconButton icon="back" label="Back" size={26} class="leave" onClick={back} /></div></div>}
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
              {others.length > 0 && (again || !chosen) && <section class="accounts"><RowTitle text="Accounts" />{others.map((account) => <AccountName key={account.userId} account={account} />)}</section>}
              <PageTitle text={server.value.ServerName ?? 'Sign in'} />
              {users.length > 0 && !chosen && <div class="people">{users.map((user) => <button type="button" key={user.Id} onClick={() => choose(user)}><Avatar name={user.Name ?? ''} user={user} size={92} /><span>{user.Name}</span></button>)}</div>}
              <form onSubmit={(event) => { event.preventDefault(); if (!chosen && !password && document.activeElement !== secret.current) return secret.current?.focus(); signIn(chosen?.Name ?? name, password) }}>
                {chosen ? <><div class="chosen-name">{chosen.Name}</div><input type="hidden" name="username" autocomplete="username" value={chosen.Name} /></> : <Field value={name} onInput={setName} placeholder="Name" name="username" complete="username" isFocused={!again && !others.length} />}
                <Field value={password} onInput={setPassword} placeholder="Password" name="password" complete="current-password" isSecret reference={secret} />
                <div class="answers">
                  <SolidButton title="Sign in" type="submit" isDisabled={!(chosen?.Name ?? name) || isBusy} />
                  {canQuickConnect && <TextOption title="Use Quick Connect" onClick={quickConnect} />}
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

function AccountName({ account }: { account: Account }) {
  const { swallow, ...holds } = useItemMenu((x, y) => openAt(x, y, [{ entries: [{ title: 'Remove', run: () => signOut(account) }] }], account.userName))
  return <button type="button" {...holds} onClick={() => { if (!swallow()) open(account) }}>{account.userName}</button>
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
        <h1 class="row-title">{account.userName}</h1>
        <form onSubmit={(event) => { event.preventDefault(); submit() }}><Field value={text} onInput={setText} placeholder="Passcode" isSecret isFocused reference={field} /></form>
        <p class="problem" role="alert">{failed ? "That isn't the passcode." : ''}</p>
        <TextOption title="Use another account" onClick={showSignIn} />
      </div>
    </main>
  )
}
