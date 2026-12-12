import { render, screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { MemoryRouter, Route, Routes } from 'react-router-dom'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import AppLayout from '../components/AppLayout'
import { useAuth } from '../context/useAuth'

vi.mock('../context/useAuth')

const renderLayout = () => render(
  <MemoryRouter initialEntries={['/']}>
    <Routes>
      <Route element={<AppLayout />}>
        <Route path="/" element={<p>page content</p>} />
        <Route path="/settings" element={<p>settings page</p>} />
      </Route>
      <Route path="/login" element={<p>login screen</p>} />
    </Routes>
  </MemoryRouter>,
)

describe('AppLayout', () => {
  beforeEach(() => {
    useAuth.mockReturnValue({
      user: { name: 'Ada Lovelace', email: 'ada@example.com' },
      logout: vi.fn().mockResolvedValue(undefined),
    })
  })

  it('renders the navigation for every module', () => {
    renderLayout()
    const links = screen.getAllByRole('link')
    const hrefs = links.map((link) => link.getAttribute('href'))
    expect(hrefs).toEqual(expect.arrayContaining(['/', '/tasks', '/todo-lists', '/voice-assistant', '/settings']))
  })

  it('renders the signed in identity in the header', () => {
    renderLayout()
    expect(screen.getAllByText('Ada Lovelace').length).toBeGreaterThan(0)
    expect(screen.getAllByText('ada@example.com').length).toBeGreaterThan(0)
    expect(screen.getAllByText('AD').length).toBeGreaterThan(0)
  })

  it('renders the routed page content', () => {
    renderLayout()
    expect(screen.getByText('page content')).toBeInTheDocument()
  })

  it('opens and closes the notifications panel', async () => {
    renderLayout()
    expect(screen.queryByText("You're all caught up.")).not.toBeInTheDocument()

    await userEvent.click(screen.getByRole('button', { name: 'Notifications' }))
    expect(await screen.findByText("You're all caught up.")).toBeInTheDocument()

    await userEvent.click(screen.getByRole('button', { name: 'Notifications' }))
    await waitFor(() => expect(screen.queryByText("You're all caught up.")).not.toBeInTheDocument())
  })

  it('navigates to profile settings from the profile menu', async () => {
    renderLayout()
    await userEvent.click(screen.getByRole('button', { name: 'Open profile menu' }))
    await userEvent.click(await screen.findByRole('button', { name: 'Profile settings' }))

    expect(await screen.findByText('settings page')).toBeInTheDocument()
  })

  it('logs out and returns to the login screen', async () => {
    const { logout } = useAuth()
    renderLayout()
    await userEvent.click(screen.getByRole('button', { name: 'Open profile menu' }))
    const profileMenu = (await screen.findByRole('button', { name: 'Profile settings' })).parentElement
    await userEvent.click(within(profileMenu).getByRole('button', { name: 'Logout' }))

    await waitFor(() => expect(logout).toHaveBeenCalled())
    expect(await screen.findByText('login screen')).toBeInTheDocument()
  })

  it('logs out from the sidebar without opening the profile menu', async () => {
    const { logout } = useAuth()
    renderLayout()
    const sidebar = document.querySelector('aside')
    await userEvent.click(within(sidebar).getByRole('button', { name: 'Logout' }))

    await waitFor(() => expect(logout).toHaveBeenCalled())
    expect(await screen.findByText('login screen')).toBeInTheDocument()
  })

  it('closes the profile menu when the notifications panel opens', async () => {
    renderLayout()
    await userEvent.click(screen.getByRole('button', { name: 'Open profile menu' }))
    expect(await screen.findByRole('button', { name: 'Profile settings' })).toBeInTheDocument()

    await userEvent.click(screen.getByRole('button', { name: 'Notifications' }))
    await waitFor(() => expect(screen.queryByRole('button', { name: 'Profile settings' })).not.toBeInTheDocument())
  })

  it('opens and closes the mobile navigation drawer', async () => {
    renderLayout()
    expect(screen.queryByLabelText('Close navigation')).not.toBeInTheDocument()

    await userEvent.click(screen.getByRole('button', { name: 'Open navigation' }))
    const drawerClose = await screen.findAllByLabelText('Close navigation')
    expect(drawerClose.length).toBeGreaterThan(0)

    await userEvent.click(drawerClose[0])
    await waitFor(() => expect(screen.queryAllByLabelText('Close navigation')).toHaveLength(0))
  })

  it('marks the current page as active in the navigation', () => {
    renderLayout()
    const dashboard = screen.getAllByRole('link', { name: 'Dashboard' })[0]
    expect(dashboard).toHaveAttribute('aria-current', 'page')
    expect(screen.getAllByRole('link', { name: 'Task Management' })[0]).not.toHaveAttribute('aria-current')
  })
})