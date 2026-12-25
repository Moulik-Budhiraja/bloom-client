import { render } from 'preact'
import './ui/theme.css'
import './styles/music.css'
import './styles/viewers.css'
import './styles/livetv.css'
import './styles/settings.css'
import './styles/player.css'
import { App } from './shell'
import { start } from './state/accounts'
import { startApp } from './state/app'
import { canHover } from './state/device'
import { followOtherTabs } from './state/preferences'
import { startRouter } from './state/router'
import { disk } from './state/storage'
import { startKeys } from './ui/keys'
import { startMetrics } from './ui/metrics'

document.documentElement.classList.toggle('touch', !canHover)
startMetrics()
startRouter()
start()
startApp()
startKeys()
followOtherTabs()
render(<App />, document.getElementById('app')!)
setTimeout(() => disk.tidy(), 8000)
