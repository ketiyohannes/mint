import { StrictMode } from 'react'
import { createRoot } from 'react-dom/client'
import '@fontsource-variable/geist'
import '@fontsource-variable/geist-mono'
import '@fontsource-variable/inter'
import '@fontsource-variable/atkinson-hyperlegible-next'
import '@fontsource-variable/newsreader'
import '@fontsource-variable/newsreader/wght-italic.css'
import '@fontsource-variable/literata'
import '@fontsource-variable/literata/wght-italic.css'
import '@fontsource-variable/jetbrains-mono'
import '@fontsource-variable/fira-code'
import 'katex/dist/katex.min.css'
import './styles.css'
import { App } from './App'
import { Popout } from './Popout'
import { paintStoredAppearance } from './lib/appearance'
import { WINDOW_VIEW } from './lib/windows'
import { AppProvider } from './state/app'

if (/Mac/.test(navigator.userAgent)) document.documentElement.dataset.platform = 'mac'
// Windows draws its window buttons over the app's top-right corner.
else if (/Windows/.test(navigator.userAgent)) document.documentElement.dataset.platform = 'win'

// Paint the theme and fonts the app last showed; Settings confirm them once they load.
paintStoredAppearance()

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <AppProvider>{WINDOW_VIEW === 'main' ? <App /> : <Popout view={WINDOW_VIEW} />}</AppProvider>
  </StrictMode>
)
