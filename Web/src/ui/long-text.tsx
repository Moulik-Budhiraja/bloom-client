import { useState } from 'preact/hooks'
import { metrics } from './metrics'
import { TextOption } from './pieces'

/** Text that folds after a few lines. */
export function LongText({ text, lines = 7 }: { text: string; lines?: number }) {
  const [isOpen, setOpen] = useState(false), size = metrics.value.body * 1.1
  return (
    <div class="long-text">
      {/* Folded, an empty line between paragraphs would only leave a hole at the end. */}
      <p class="selectable" style={isOpen ? { fontSize: size } : { fontSize: size, WebkitLineClamp: lines }}>{isOpen ? text : text.split(/\n+/).join('\n')}</p>
      {text.length > lines * 95 && <TextOption title={isOpen ? 'Less' : 'More'} size={size} onClick={() => setOpen(!isOpen)} />}
    </div>
  )
}
