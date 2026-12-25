import { programEnd, programStart } from '../api/item'
import { time } from '../api/format'
import type { Item } from '../api/types'
import { open, play } from '../state/app'
import type { CardProps } from './card'

export const isToday = (date: Date) => date.toDateString() === new Date().toDateString()
/** Something in the guide. What's on now plays its channel, and what comes later opens its page. */
export function programCard(program: Item, width?: number): CardProps {
  const start = programStart(program), end = programEnd(program), isOn = !!start && start.getTime() <= Date.now()
  const when = !start ? null : isOn ? `Until ${time(end ?? new Date())}` : isToday(start) ? time(start) : start.toLocaleString([], { weekday: 'short', hour: 'numeric', minute: '2-digit' })
  return {
    item: program, shape: 'wide', width, subtitle: [program.ChannelName, when].filter(Boolean).join(' · '), plays: isOn, isRecording: program.TimerId != null,
    action: () => { if (isOn && program.ChannelId) play({ Id: program.ChannelId, Name: program.ChannelName, Type: 'TvChannel' }); else open(program) },
  }
}
