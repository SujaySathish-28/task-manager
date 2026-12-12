import { render, screen } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import DownloadApp from '../components/DownloadApp'

const DEFAULT_URL = 'https://github.com/SujaySathish-28/task-manager/releases/latest/download/Taskflow-Setup.exe'

afterEach(() => {
  delete window.taskflowDesktop
  vi.unstubAllEnvs()
})

describe('DownloadApp', () => {
  it('links to the latest Windows installer', () => {
    render(<DownloadApp />)
    const link = screen.getByRole('link', { name: /download for windows/i })
    expect(link).toHaveAttribute('href', DEFAULT_URL)
    expect(link).toHaveAttribute('target', '_blank')
  })

  it('uses the configured download URL', () => {
    vi.stubEnv('VITE_DESKTOP_DOWNLOAD_URL', 'https://example.com/Taskflow-Setup.exe')
    render(<DownloadApp />)
    expect(screen.getByRole('link', { name: /download for windows/i })).toHaveAttribute('href', 'https://example.com/Taskflow-Setup.exe')
  })

  it('hides the compact download link inside the desktop app', () => {
    window.taskflowDesktop = { isDesktop: true, version: '1.0.0' }
    const { container } = render(<DownloadApp variant="compact" />)
    expect(container).toBeEmptyDOMElement()
  })

  it('shows the installed version inside the desktop app', () => {
    window.taskflowDesktop = { isDesktop: true, version: '1.0.0' }
    render(<DownloadApp />)
    expect(screen.getByText(/using the Taskflow desktop app \(v1\.0\.0\)/i)).toBeInTheDocument()
  })
})
