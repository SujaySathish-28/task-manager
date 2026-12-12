import { render, screen, waitFor } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { MemoryRouter, Route, Routes } from 'react-router-dom'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import { AuthProvider } from '../context/AuthContext'
import { useAuth } from '../context/useAuth'
import ProtectedRoute from '../components/ProtectedRoute'

const authService = vi.hoisted(() => ({
  getCsrfToken: vi.fn(),
  getCurrentUser: vi.fn(),
  login: vi.fn(),
  logout: vi.fn(),
}))

vi.mock('../services/authService', () => authService)

const user = { id: 'u1', name: 'Ada Lovelace', email: 'ada@example.com' }

const Probe = () => {
  const { user: currentUser, loading, isAuthenticated } = useAuth()
  if (loading) return <p>hydrating</p>
  return <p>{isAuthenticated ? `signed in as ${currentUser.name}` : 'signed out'}</p>
}

const renderWithProvider = (children) => render(<AuthProvider>{children}</AuthProvider>)

describe('AuthProvider', () => {
  beforeEach(() => {
    authService.getCsrfToken.mockResolvedValue({ data: { data: { csrfToken: 'token' } } })
    authService.getCurrentUser.mockResolvedValue({ data: { data: { user } } })
  })

  it('hydrates an existing session on mount', async () => {
    renderWithProvider(<Probe />)
    expect(await screen.findByText('signed in as Ada Lovelace')).toBeInTheDocument()
    expect(authService.getCsrfToken).toHaveBeenCalledTimes(1)
  })

  it('treats the session as signed out when hydration fails', async () => {
    authService.getCurrentUser.mockRejectedValue(new Error('unauthorized'))
    renderWithProvider(<Probe />)
    expect(await screen.findByText('signed out')).toBeInTheDocument()
  })

  it('signs the user in and stores the returned profile', async () => {
    authService.getCurrentUser.mockRejectedValue(new Error('unauthorized'))
    authService.login.mockResolvedValue({ data: { data: { user }, message: 'Logged in successfully.' } })

    const LoginButton = () => {
      const { login, isAuthenticated } = useAuth()
      if (isAuthenticated) return <p>signed in as {user.name}</p>
      return <button type="button" onClick={() => login({ email: user.email, password: 'StrongPass123' })}>Log in</button>
    }

    renderWithProvider(<LoginButton />)
    await userEvent.click(await screen.findByRole('button', { name: 'Log in' }))

    await waitFor(() => expect(authService.login).toHaveBeenCalledWith({ email: user.email, password: 'StrongPass123' }))
    expect(await screen.findByText(`signed in as ${user.name}`)).toBeInTheDocument()
  })

  it('clears the user on logout even when the request fails', async () => {
    authService.logout.mockRejectedValue(new Error('network'))
    const LogoutButton = () => {
      const { logout, isAuthenticated } = useAuth()
      return isAuthenticated ? <button type="button" onClick={() => { logout() }}>Log out</button> : <p>signed out</p>
    }

    renderWithProvider(<LogoutButton />)
    await userEvent.click(await screen.findByRole('button', { name: 'Log out' }))
    expect(await screen.findByText('signed out')).toBeInTheDocument()
  })

  it('never rejects logout, so a failed request cannot surface as an unhandled error', async () => {
    authService.logout.mockRejectedValue(new Error('network'))
    let result
    const LogoutProbe = () => {
      const { logout } = useAuth()
      return <button type="button" onClick={async () => { result = await logout() }}>Log out</button>
    }

    renderWithProvider(<LogoutProbe />)
    await userEvent.click(await screen.findByRole('button', { name: 'Log out' }))
    await waitFor(() => expect(result).toBeUndefined())
  })

  it('exposes updateUser so profile edits propagate to the session', async () => {
    const Updater = () => {
      const { user: currentUser, updateUser } = useAuth()
      return <button type="button" onClick={() => updateUser({ ...currentUser, name: 'Renamed' })}>Rename</button>
    }

    renderWithProvider(<><Probe /><Updater /></>)
    await userEvent.click(await screen.findByRole('button', { name: 'Rename' }))
    expect(await screen.findByText('signed in as Renamed')).toBeInTheDocument()
  })
})

describe('ProtectedRoute', () => {
  beforeEach(() => {
    authService.getCsrfToken.mockResolvedValue({ data: { data: { csrfToken: 'token' } } })
    authService.getCurrentUser.mockResolvedValue({ data: { data: { user } } })
    authService.logout.mockResolvedValue({ data: { data: { user: null } } })
  })

  const renderRoutes = () => render(
    <MemoryRouter initialEntries={['/settings']}>
      <AuthProvider>
        <Routes>
          <Route element={<ProtectedRoute />}>
            <Route path="/settings" element={<p>protected settings</p>} />
          </Route>
          <Route path="/login" element={<p>login page</p>} />
        </Routes>
      </AuthProvider>
    </MemoryRouter>,
  )

  it('renders the protected page for an authenticated session', async () => {
    renderRoutes()
    expect(await screen.findByText('protected settings')).toBeInTheDocument()
  })

  it('redirects an anonymous visitor to the login page', async () => {
    authService.getCurrentUser.mockRejectedValue(new Error('unauthorized'))
    renderRoutes()
    expect(await screen.findByText('login page')).toBeInTheDocument()
  })
})