// Choices that a film and an audiobook share.
import { TextOption } from '../ui/pieces'
import { playback } from './playback'
import { speedText } from './controls'

const SPEEDS = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4]
export const SpeedOptions = () => <>{SPEEDS.map((speed) => <TextOption key={speed} title={speedText(speed)} isOn={playback.speed.value === speed} role="radio" onClick={() => playback.setSpeed(speed)} />)}</>

export function SleepOptions() {
  const timer = playback.sleepTimer.value
  return (
    <>
      <TextOption title="Off" isOn={!timer} role="radio" onClick={() => playback.setSleepTimer(null)} />
      {[15, 30, 45, 60, 90].map((minutes) => <TextOption key={minutes} title={`${minutes} min`} isOn={!!timer && timer !== 'end' && timer.minutes === minutes} role="radio" onClick={() => playback.setSleepTimer({ at: Date.now() + minutes * 60_000, minutes })} />)}
      <TextOption title="End of this" isOn={timer === 'end'} role="radio" onClick={() => playback.setSleepTimer('end')} />
    </>
  )
}
