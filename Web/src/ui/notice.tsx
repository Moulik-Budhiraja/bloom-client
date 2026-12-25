import { useState } from 'preact/hooks'
import { playback } from '../player/playback'
import { dismissNotice, isImmersive, notice, type Notice } from '../state/app'
import { Field, TextOption } from './pieces'
import { showsFooter } from './bar'
import { isCompact } from './metrics'

/** What the app has to say, at the foot of the window. */
export function NoticeLine() {
  const now = notice.value
  return now ? <Line key={now.id} notice={now} /> : null
}

function Line({ notice: { text, answers, placeholder, submit, isSecret, canBeEmpty } }: { notice: Notice }) {
  const [value, setValue] = useState('')
  const finish = () => { const words = isSecret ? value : value.trim(); if (!words && !canBeEmpty) return; dismissNotice(); submit?.(words) }
  // The same as in the apps: never over the buttons of a title's page.
  const isAtTop = isCompact.value && isImmersive.value && !playback.showsPlayer.value && !placeholder
  return (
    <div class={`notice ${isAtTop ? 'at-top' : ''} ${placeholder ? 'asks' : ''} ${playback.showsPlayer.value ? 'playing' : isImmersive.value ? 'immersive' : ''} ${!isAtTop && (showsFooter() || (isCompact.value && !isImmersive.value)) ? 'over-bar' : ''}`} role={answers.length || placeholder ? 'dialog' : 'status'} aria-label={text}>
      <div>
        <span>{text}</span>
        {placeholder && <form style={{ display: 'contents' }} onSubmit={(event) => { event.preventDefault(); finish() }}><Field value={value} onInput={setValue} placeholder={placeholder} isSecret={isSecret} isFocused /></form>}
        {placeholder && <div class="answers"><TextOption title="Done" isOn onClick={finish} /><TextOption title="Cancel" onClick={dismissNotice} /></div>}
        {answers.length > 0 && <div class="answers">{answers.map((answer, i) => <TextOption key={answer.title} title={answer.title} isOn={i === 0} onClick={() => { dismissNotice(); answer.run() }} />)}</div>}
      </div>
    </div>
  )
}
