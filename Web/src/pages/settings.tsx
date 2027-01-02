import { useEffect, useLayoutEffect, useRef, useState } from 'preact/hooks'
import { languageName, title as titleOf } from '../api/item'
import type { User, UserConfiguration } from '../api/types'
import { choosePlayer, player, players } from '../player/external'
import { playback } from '../player/playback'
import { SUBTITLE_FONTS, subtitleStyle } from '../player/subtitle-style'
import { client } from '../state/accounts'
import { hiddenLibraries, isLibraryHidden, libraries, show, user } from '../state/app'
import { store, useIsActive, usePageTitle } from '../state/pages'
import { change, HOME_SECTIONS, refreshSettings, SEGMENT_ACTIONS, settings, SUBTITLE_HEIGHTS, SUBTITLE_SIZES, VIDEO_MBPS, type HomeSection } from '../state/preferences'
import { showsMissing } from '../state/requests'
import { isCompact, metrics } from '../ui/metrics'
import { Choices, FadingLine, PageTitle, TextOption } from '../ui/pieces'
import { PageScroll } from '../ui/scroll'
import { AccountPart } from './settings-account'
import { Choice, Percent, SettingsBlock, SettingsLine, SWITCH, Toggle } from './settings-pieces'

const PARTS = { Playback: PlaybackPart, Sound: SoundPart, Subtitles: SubtitlesPart, Look: LookPart, Home: HomePart, Account: AccountPart }
type Tab = keyof typeof PARTS
const TABS = (Object.keys(PARTS) as Tab[]).map((one) => [one, one] as const)

export function SettingsPage({ account }: { account?: boolean }) {
  const [tab, setTab] = useState<Tab>(account ? 'Account' : 'Playback'), isActive = useIsActive(), Part = PARTS[tab]
  usePageTitle('Settings')
  useEffect(() => { if (isActive) { refreshUser(); refreshSettings() } }, [isActive])
  return (
    <PageScroll>
      <div class="settings inset-x">
        <div class="settings-top">{!isCompact.value && <PageTitle text="Settings" />}<Choices options={TABS} value={tab} onChange={setTab} size={metrics.value.nav} isTabs label="Settings" /></div>
        <div key={tab} class="settings-part appears" role="tabpanel" aria-label={tab}><Part /></div>
      </div>
    </PageScroll>
  )
}

// MARK: What the server keeps, which follows the person to every device

function follow(now: User) {
  // Which sound and subtitles something has goes by these.
  if (JSON.stringify(now.Configuration) !== JSON.stringify(user.peek()?.Configuration)) playback.forget()
  user.value = now
  const missing = now.Configuration?.DisplayMissingEpisodes === true
  if (missing !== showsMissing.value) { showsMissing.value = missing; store.expire() }
}

let saving: Promise<unknown> = Promise.resolve()
/** Saving sends all of them back, so they're asked for again in case another device has changed some. */
async function refreshUser() {
  await saving.catch(() => {})
  const owner = client.peek(), before = user.peek(), me = await owner?.me().catch(() => null)
  if (me && client.peek() === owner && user.peek() === before) follow(me)
}
async function editConfiguration<K extends keyof UserConfiguration>(name: K, value: UserConfiguration[K]) {
  const owner = client.peek(), before = user.peek()?.Configuration
  if (!owner) return
  // It isn't known yet what else there is to send along.
  if (!before) { show("The server didn't save that."); return void refreshUser() }
  const changed = { ...before, [name]: value }, set = (configuration: UserConfiguration) => follow({ ...user.peek()!, Configuration: configuration })
  set(changed)
  // One after the other, so that the last choice is also the last to arrive.
  const mine = saving = saving.catch(() => {}).then(() => owner.saveConfiguration(changed))
  try { await mine; playback.forget() } catch {
    if (client.peek() === owner) { set({ ...user.peek()!.Configuration, [name]: before[name] }); show("The server didn't save that.") }
  }
}

function UserToggle({ title, setting }: { title: string; setting: 'PlayDefaultAudioTrack' | 'RememberAudioSelections' | 'RememberSubtitleSelections' | 'DisplayMissingEpisodes' }) {
  return <SettingsLine title={title}><Choices label={title} options={SWITCH} value={user.value?.Configuration?.[setting] === true} onChange={(isOn) => editConfiguration(setting, isOn)} /></SettingsLine>
}

const LANGUAGES = ['', 'eng', 'spa', 'fre', 'ger', 'ita', 'por', 'dut', 'pol', 'swe', 'dan', 'nor', 'fin', 'tur', 'ara', 'hin', 'jpn', 'kor', 'chi', 'rus', 'ukr']
function LanguageLine({ title, setting }: { title: string; setting: 'AudioLanguagePreference' | 'SubtitleLanguagePreference' }) {
  const now = user.value?.Configuration?.[setting] ?? '', codes = LANGUAGES.includes(now) ? LANGUAGES : [...LANGUAGES, now]
  return <SettingsLine title={title}><Choices label={title} options={codes.map((code) => [code, code ? languageName(code) ?? code : 'Any'] as const)} value={now} onChange={(code) => editConfiguration(setting, code || undefined)} /></SettingsLine>
}

// MARK: Playback

const BITRATES = [[0, 'Original'], ...VIDEO_MBPS.map((one) => [one * 1e6, `${one} Mbps`] as const)] as const
const SEGMENTS = { Intro: 'Intros', Recap: 'Recaps', Outro: 'Credits', Preview: 'Previews', Commercial: 'Ads' }
const seconds = (...all: number[]) => all.map((one) => [one, `${one} s`] as const)

function PlaybackPart() {
  const hasTouch = navigator.maxTouchPoints > 0
  return (
    <>
      <SettingsBlock title="Quality">
        <Choice title="At home" setting="homeBitrate" options={BITRATES} />
        <Choice title="Away from home" setting="awayBitrate" options={BITRATES} />
        <Choice title="Largest picture" setting="maxHeight" options={[[0, 'Any'], [2160, '4K'], [1080, '1080p'], [720, '720p']]} />
        <SpeedTest />
      </SettingsBlock>
      <SettingsBlock title="Picture">
        <Choice title="HDR" setting="hdr" options={[['automatic', 'Automatic'], ['off', 'Off']]} />
      </SettingsBlock>
      <SettingsBlock title="While watching">
        <Toggle title="Play the next episode" setting="playNext" />
        <Choice title="Ask if you're still watching" setting="stillWatchingAfter" options={[[0, 'Never'], [2, 'After 2 episodes'], [3, '3'], [5, '5']]} />
        <Choice title="Skip back" setting="skipBack" options={seconds(5, 10, 15, 30)} />
        <Choice title="Skip forward" setting="skipForward" options={seconds(5, 10, 15, 30, 60)} />
        <Choice title="Rewind when resuming" setting="resumeRewind" options={[[0, 'Off'], ...seconds(5, 10, 20)]} />
        <Toggle title="Remember the speed" setting="rememberSpeed" />
        <Toggle title="Show time left" setting="showsRemainingTime" />
        {playback.canFillScreen() && <Toggle title="Start in full screen" setting="openFullScreen" />}
        {hasTouch && <Choice title="Hold the picture to play at" setting="holdSpeed" options={[[0, 'Off'], [1.5, '1.5×'], [2, '2×'], [3, '3×']]} />}
        {hasTouch && <Toggle title={playback.canSetVolume ? "Slide for brightness and volume" : "Slide for brightness"} setting="slidesLevels" />}
        <Choice title="Hide the controls after" setting="controlsSeconds" options={seconds(2, 3, 4, 6, 10)} />
        <Toggle title="Trailers before movies" setting="cinemaMode" />
      </SettingsBlock>
      <SettingsBlock title="Skipping">
        {Object.entries(SEGMENTS).map(([kind, title]) => (
          <SettingsLine key={kind} title={title} setting={`segmentActions.${kind}`}><Choices label={title} options={SEGMENT_ACTIONS} value={settings.value.segmentActions[kind]} onChange={(action) => change({ segmentActions: { ...settings.value.segmentActions, [kind]: action } })} /></SettingsLine>
        ))}
      </SettingsBlock>
      {players.length > 1 && <SettingsBlock title="Another player">
        <SettingsLine title="Play videos in">
          <Choices label="Play videos in" options={players.map((name) => [name, name] as const)} value={player.value} onChange={choosePlayer} />
        </SettingsLine>
      </SettingsBlock>}
    </>
  )
}

function SpeedTest() {
  const [isTesting, setTesting] = useState(false), [speed, setSpeed] = useState<number | null>(null)
  const test = async () => {
    if (isTesting) return
    setTesting(true)
    const found = await client.peek()?.measureSpeed(20_000_000).catch(() => null) ?? null
    setSpeed(found)
    if (found === null) show("The server didn't answer the test.")
    setTesting(false)
  }
  return <SettingsLine title="Connection"><FadingLine><TextOption title={isTesting ? 'Testing…' : speed === null ? 'Test the speed' : `${Math.floor(speed)} Mbps, test again`} isOn={speed !== null} onClick={test} /></FadingLine></SettingsLine>
}

// MARK: Sound

function SoundPart() {
  return (
    <>
      <SettingsBlock title="Output">
        <Choice title="Channels" setting="audioChannels" options={[[0, 'Automatic'], [2, 'Stereo'], [6, '5.1']]} />
        <Choice title="Even out loudness" setting="normalization" options={[['off', 'Off'], ['track', 'By track'], ['album', 'By album']]} />
      </SettingsBlock>
      <SettingsBlock title="Language">
        <LanguageLine title="Preferred audio" setting="AudioLanguagePreference" />
        <UserToggle title="Use the file's own default" setting="PlayDefaultAudioTrack" />
        <UserToggle title="Remember what you pick" setting="RememberAudioSelections" />
      </SettingsBlock>
      <SettingsBlock title="Music">
        <Choice title="Quality" setting="musicBitrate" options={[[0, 'Original'], [320_000, '320 kbps'], [192_000, '192 kbps'], [128_000, '128 kbps']]} />
        <Toggle title="Theme music on show pages" setting="showBackdropMusic" />
        {settings.value.showBackdropMusic && <Choice title="Theme volume" setting="backdropMusicVolume" options={[[20, 'Quiet'], [40, 'Medium'], [75, 'Loud']]} />}
      </SettingsBlock>
    </>
  )
}

// MARK: Subtitles

const MODES = [['Default', 'Default'], ['Always', 'Always'], ['OnlyForced', 'Only foreign speech'], ['Smart', 'When the audio is foreign'], ['None', 'Never']] as const
const FONTS = [['', 'Bloom'], ['Helvetica Neue', 'Helvetica'], ['Avenir Next', 'Avenir'], ['Georgia', 'Georgia'], ['Verdana', 'Verdana'], ['Courier New', 'Courier']] as const

let pen: CanvasRenderingContext2D | null = null
const lengthIn = (fonts: string) => { pen ??= document.createElement('canvas').getContext('2d')!; pen.font = `40px ${fonts}`; return pen.measureText('What brings you to the land').width }
/** Not every device has each of them. One that's missing is exactly as wide as whatever takes its place. */
const hasFont = (name: string) => SUBTITLE_FONTS[name].split(', ').slice(0, -1).some((font) => ['serif', 'monospace'].some((other) => lengthIn(`${font}, ${other}`) !== lengthIn(other)))

function SubtitlesPart() {
  const look = settings.value, mode = user.value?.Configuration?.SubtitleMode ?? 'Default', [fonts] = useState(() => FONTS.filter(([name]) => !name || hasFont(name)))
  const selected = FONTS.find(([name]) => name === look.subtitleFont)
  return (
    <>
      <div class="subtitle-preview" role="img" aria-label="Subtitle preview"><p style={{ ...subtitleStyle(look, 620), bottom: 20 + look.subtitlePosition * 1.2 }}>{'What brings you to the land\nof the gatekeepers?'}</p></div>
      <SettingsBlock title="When to show them">
        <SettingsLine title="Subtitles"><Choices label="Subtitles" options={MODES} value={mode as (typeof MODES)[number][0]} onChange={(one) => editConfiguration('SubtitleMode', one)} /></SettingsLine>
        <LanguageLine title="Preferred language" setting="SubtitleLanguagePreference" />
        <UserToggle title="Remember what you pick" setting="RememberSubtitleSelections" />
      </SettingsBlock>
      <SettingsBlock title="Look">
        <Percent title="Size" setting="subtitleSize" range={SUBTITLE_SIZES} by={10} />
        <Percent title="Height" setting="subtitlePosition" range={SUBTITLE_HEIGHTS} by={4} less="lower" more="higher" />
        <Choice title="Font" setting="subtitleFont" options={selected && !fonts.includes(selected) ? [...fonts, selected] : fonts} />
        <Choice title="Color" setting="subtitleColor" options={[['#FFFFFF', 'White'], ['#F2E7C9', 'Cream'], ['#FFE34D', 'Yellow'], ['#C8C8C8', 'Gray']]} />
        <Toggle title="Bold" setting="subtitleBold" />
        <Toggle title="Outline" setting="subtitleOutline" />
        <Percent title="Text strength" setting="subtitleOpacity" range={[30, 100]} by={10} less="weaker" more="stronger" />
        <Percent title="Background" setting="subtitleBackground" range={[0, 100]} by={10} less="lighter" more="darker" />
      </SettingsBlock>
      <SettingsBlock title="Advanced">
        <Toggle title="Restyle designed subtitles" setting="subtitleOverrideStyled" />
        <Toggle title="Burn in when converting" setting="burnInSubtitles" />
      </SettingsBlock>
    </>
  )
}

// MARK: Look

function LookPart() {
  return (
    <>
      <SettingsBlock title="Sizes">
        <Percent title="Posters" setting="cardSize" range={[60, 180]} by={10} />
        <Percent title="Text" setting="textSize" range={[80, 140]} by={5} />
      </SettingsBlock>
      <SettingsBlock title="Posters">
        <Toggle title="Names underneath" setting="showsNames" />
        <Toggle title="Mark what's watched" setting="showsWatchedMarks" />
      </SettingsBlock>
      <SettingsBlock title="Title pages">
        <Choice title="Titles" setting="showsLogos" options={[[true, 'Logo'], [false, 'Text']]} />
      </SettingsBlock>
    </>
  )
}

// MARK: Home

function HomePart() {
  return (
    <>
      <SettingsBlock title="Rows" setting="homeSections"><HomeRows /></SettingsBlock>
      <SettingsBlock title="Next up">
        <Choice title="Forget shows after" setting="nextUpDays" options={[[30, 'A month'], [90, '3 months'], [365, 'A year'], [36500, 'Never']]} />
        <Toggle title="Include shows you're rewatching" setting="nextUpRewatching" />
      </SettingsBlock>
      <SettingsBlock title="Libraries">
        {libraries.value.map((library) => (
          <SettingsLine key={library.Id} title={titleOf(library)} setting={`hiddenLibraries.${library.Id}`}>
            <Choices label={titleOf(library)} options={[[false, 'Show'], [true, 'Hide']]} value={isLibraryHidden(library)} onChange={(isHidden) => change({ hiddenLibraries: hiddenLibraries(library, isHidden) })} />
          </SettingsLine>
        ))}
        <UserToggle title="Show missing episodes" setting="DisplayMissingEpisodes" />
      </SettingsBlock>
    </>
  )
}

/** The rows of the home page in their order, and then those that are off. */
function HomeRows() {
  const shown = settings.value.homeSections, all = [...shown, ...(Object.keys(HOME_SECTIONS) as HomeSection[]).filter((one) => !shown.includes(one))]
  const list = useRef<HTMLDivElement>(null), last = useRef<{ tops: Map<Element, number>; focus: Element | null } | null>(null)
  const move = (at: number, by: 1 | -1) => {
    const next = [...shown], rows = [...list.current!.children]
    ;[next[at], next[at + by]] = [next[at + by], next[at]]
    last.current = { tops: new Map(rows.map((row) => [row, row.getBoundingClientRect().top])), focus: list.current!.contains(document.activeElement) ? document.activeElement : null }
    change({ homeSections: next })
  }
  useLayoutEffect(() => {
    const before = last.current
    last.current = null
    if (!before) return
    // A row loses the keyboard when it moves in the page, and its button may have nowhere further to go.
    const button = before.focus?.matches(':disabled') ? before.focus.parentElement!.querySelector('.icon-button:enabled') : before.focus
    if (button instanceof HTMLElement && button !== document.activeElement) button.focus({ preventScroll: true })
    if (matchMedia('(prefers-reduced-motion: reduce)').matches) return
    for (const [row, top] of before.tops) {
      for (const old of row.getAnimations()) old.cancel()
      const way = top - row.getBoundingClientRect().top
      if (way) row.animate([{ transform: `translateY(${way}px)` }, { transform: 'none' }], { duration: 200, easing: 'ease-out' })
    }
  }, [shown])
  return (
    <div class="settings-rows" ref={list}>
      {all.map((section) => {
        const at = shown.indexOf(section), isOn = at >= 0, name = HOME_SECTIONS[section]
        const turn = (on: boolean) => { if (on !== isOn) change({ homeSections: on ? [...shown, section] : shown.filter((one) => one !== section) }) }
        return (
          <SettingsLine key={section} title={name}>
            <FadingLine>
              <div class="switch" role="radiogroup" aria-label={name}>{SWITCH.map(([on, title]) => <TextOption key={title} title={title} isOn={on === isOn} role="radio" onClick={() => turn(on)} />)}</div>
              {isOn && <><Arrow name={name} isUp isDisabled={at === 0} onClick={() => move(at, -1)} /><Arrow name={name} isDisabled={at === shown.length - 1} onClick={() => move(at, 1)} /></>}
            </FadingLine>
          </SettingsLine>
        )
      })}
    </div>
  )
}
function Arrow({ name, isUp = false, isDisabled, onClick }: { name: string; isUp?: boolean; isDisabled: boolean; onClick: () => void }) {
  const label = isUp ? 'Move up' : 'Move down'
  return (
    <button type="button" class="icon-button" title={label} aria-label={`${label}: ${name}`} disabled={isDisabled} onClick={onClick}>
      <svg class="icon" viewBox="0 0 24 24" aria-hidden="true"><path d={isUp ? 'M12 21V3M4.5 10.5 12 3l7.5 7.5' : 'M12 3v18M4.5 13.5 12 21l7.5-7.5'} /></svg>
    </button>
  )
}
