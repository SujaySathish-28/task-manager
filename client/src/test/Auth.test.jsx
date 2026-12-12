import { render, screen, waitFor } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { MemoryRouter, Route, Routes } from 'react-router-dom'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import Login from '../pages/Login'
import Signup from '../pages/Signup'
import NotFound from '../pages/NotFound'
import { useAuth } from '../context/useAuth'

const authService = vi.hoisted(() => ({
  getCsrfToken: vi.fn(),
  getCurrentUser: vi.fn(),
  login: vi.fn(),
  logout: vi.fn(),
  signup: vi.fn(),
}))

vi.mock('../services/authService', () => authService)
vi.mock('../context/useAuth')

const fail = (message, status = 401) => ({ response: { data: { success: false, data: null, error: { message } }, status } })

const renderRoutes = (routes, path) => render(
  <MemoryRouter initialEntries={[path]}>
    <Routes>
      {Object.entries(routes).map(([routePath, element]) => <Route key={routePath} path={routePath} element={element} />)}
    </Routes>
  </MemoryRouter>,
)

const signupRoutes = { '/': <Signup />, '/login': <p>login screen</p> }
const loginRoutes = { '/login': <Login />, '/': <p>home screen</p>, '/tasks': <p>tasks screen</p> }

describe('Signup', () => {
  beforeEach(() => {
    useAuth.mockReturnValue({ login: vi.fn(), user: null })
    authService.getCsrfToken.mockResolvedValue({ data: { data: { csrfToken: 'token' } } })
    authService.signup.mockResolvedValue({ data: { success: true, data: { user: {} }, message: 'Account created.' } })
  })

  const fill = async (overrides = {}) => {
    const form = { name: 'Ada Lovelace', email: 'ada@example.com', password: 'StrongPass123', confirmPassword: 'StrongPass123', ...overrides }
    await userEvent.type(screen.getByLabelText('Name'), form.name)
    await userEvent.type(screen.getByLabelText('Email'), form.email)
    await userEvent.type(screen.getByLabelText('Password'), form.password)
    await userEvent.type(screen.getByLabelText('Confirm password'), form.confirmPassword)
    return form
  }

  it('rejects a short name without calling the API', async () => {
    renderRoutes(signupRoutes, '/')
    await userEvent.type(screen.getByLabelText('Name'), 'A')
    await userEvent.click(screen.getByRole('button', { name: 'Create account' }))

    expect(await screen.findByRole('alert')).toHaveTextContent('Name must be at least 2 characters.')
    expect(authService.signup).not.toHaveBeenCalled()
  })

  it('rejects an email that passes browser validation but is not a real address', async () => {
    renderRoutes(signupRoutes, '/')
    await userEvent.type(screen.getByLabelText('Name'), 'Ada Lovelace')
    await userEvent.type(screen.getByLabelText('Email'), 'ada@example')
    await userEvent.click(screen.getByRole('button', { name: 'Create account' }))

    expect(await screen.findByRole('alert')).toHaveTextContent('Enter a valid email address.')
    expect(authService.signup).not.toHaveBeenCalled()
  })

  it('lets the browser block submission of an obviously malformed email', async () => {
    renderRoutes(signupRoutes, '/')
    await userEvent.type(screen.getByLabelText('Name'), 'Ada Lovelace')
    await userEvent.type(screen.getByLabelText('Email'), 'not-an-email')
    await userEvent.click(screen.getByRole('button', { name: 'Create account' }))

    expect(authService.signup).not.toHaveBeenCalled()
    expect(screen.queryByRole('alert')).not.toBeInTheDocument()
  })

  it('rejects a short password', async () => {
    renderRoutes(signupRoutes, '/')
    await userEvent.type(screen.getByLabelText('Name'), 'Ada Lovelace')
    await userEvent.type(screen.getByLabelText('Email'), 'ada@example.com')
    await userEvent.type(screen.getByLabelText('Password'), 'short')
    await userEvent.click(screen.getByRole('button', { name: 'Create account' }))

    expect(await screen.findByRole('alert')).toHaveTextContent('Password must be at least 8 characters.')
  })

  it('rejects mismatched password confirmation', async () => {
    renderRoutes(signupRoutes, '/')
    await userEvent.type(screen.getByLabelText('Name'), 'Ada Lovelace')
    await userEvent.type(screen.getByLabelText('Email'), 'ada@example.com')
    await userEvent.type(screen.getByLabelText('Password'), 'StrongPass123')
    await userEvent.type(screen.getByLabelText('Confirm password'), 'Different123')
    await userEvent.click(screen.getByRole('button', { name: 'Create account' }))

    expect(await screen.findByRole('alert')).toHaveTextContent('Passwords do not match.')
    expect(authService.signup).not.toHaveBeenCalled()
  })

  it('redirects to login with a success message after signup', async () => {
    renderRoutes(signupRoutes, '/')
    const form = await fill()
    await userEvent.click(screen.getByRole('button', { name: 'Create account' }))

    await waitFor(() => expect(authService.signup).toHaveBeenCalledWith(form))
    expect(await screen.findByText('login screen')).toBeInTheDocument()
  })

  it('reports a duplicate account error returned by the server', async () => {
    authService.signup.mockRejectedValue(fail('An account with this email already exists.', 409))
    renderRoutes(signupRoutes, '/')
    await fill()
    await userEvent.click(screen.getByRole('button', { name: 'Create account' }))

    expect(await screen.findByRole('alert')).toHaveTextContent('An account with this email already exists.')
  })
})

describe('Login', () => {
  beforeEach(() => {
    const login = vi.fn().mockResolvedValue({ data: { data: { user: { id: 'u1', name: 'Ada' } } } })
    useAuth.mockReturnValue({ login, user: null })
    authService.login.mockResolvedValue({ data: { data: { user: { id: 'u1', name: 'Ada' } } } })
    authService.getCsrfToken.mockResolvedValue({ data: { data: { csrfToken: 'token' } } })
  })

  it('requires both fields before submitting', async () => {
    const { login } = useAuth()
    renderRoutes(loginRoutes, '/login')
    await userEvent.click(screen.getByRole('button', { name: 'Sign in' }))

    expect(await screen.findByRole('alert')).toHaveTextContent('Email and password are required.')
    expect(login).not.toHaveBeenCalled()
  })

  it('signs in through the auth context and lands on the overview', async () => {
    const { login } = useAuth()
    renderRoutes(loginRoutes, '/login')
    await userEvent.type(screen.getByLabelText('Email'), 'ada@example.com')
    await userEvent.type(screen.getByLabelText('Password'), 'StrongPass123')
    await userEvent.click(screen.getByRole('button', { name: 'Sign in' }))

    await waitFor(() => expect(login).toHaveBeenCalledWith({ email: 'ada@example.com', password: 'StrongPass123' }))
    expect(await screen.findByText('home screen')).toBeInTheDocument()
  })

  it('returns to the page the user originally requested', async () => {
    useAuth.mockReturnValue({ login: vi.fn().mockResolvedValue({ data: { data: { user: { id: 'u1' } } } }), user: null })
    render(
      <MemoryRouter initialEntries={[{ pathname: '/login', state: { from: { pathname: '/tasks' } } }]}>
        <Routes>
          <Route path="/login" element={<Login />} />
          <Route path="/tasks" element={<p>tasks screen</p>} />
        </Routes>
      </MemoryRouter>,
    )
    await userEvent.type(screen.getByLabelText('Email'), 'ada@example.com')
    await userEvent.type(screen.getByLabelText('Password'), 'StrongPass123')
    await userEvent.click(screen.getByRole('button', { name: 'Sign in' }))

    expect(await screen.findByText('tasks screen')).toBeInTheDocument()
  })

  it('shows the server message when credentials are rejected', async () => {
    useAuth.mockReturnValue({ login: vi.fn().mockRejectedValue(fail('Invalid email or password.')), user: null })
    renderRoutes(loginRoutes, '/login')
    await userEvent.type(screen.getByLabelText('Email'), 'ada@example.com')
    await userEvent.type(screen.getByLabelText('Password'), 'WrongPass123')
    await userEvent.click(screen.getByRole('button', { name: 'Sign in' }))

    expect(await screen.findByRole('alert')).toHaveTextContent('Invalid email or password.')
  })

  it('falls back to a generic message when the error carries no server text', async () => {
    useAuth.mockReturnValue({ login: vi.fn().mockRejectedValue(new Error('network')), user: null })
    renderRoutes(loginRoutes, '/login')
    await userEvent.type(screen.getByLabelText('Email'), 'ada@example.com')
    await userEvent.type(screen.getByLabelText('Password'), 'StrongPass123')
    await userEvent.click(screen.getByRole('button', { name: 'Sign in' }))

    expect(await screen.findByRole('alert')).toHaveTextContent('Unable to log in. Please try again.')
  })

  it('shows the signup success message when redirected after registration', async () => {
    render(
      <MemoryRouter initialEntries={[{ pathname: '/login', state: { message: 'Account created. Please sign in.' } }]}>
        <Routes>
          <Route path="/login" element={<Login />} />
        </Routes>
      </MemoryRouter>,
    )
    expect(await screen.findByText('Account created. Please sign in.')).toBeInTheDocument()
  })
})

describe('NotFound', () => {
  it('renders a 404 view with a way back to the overview', () => {
    renderRoutes({ '/': <NotFound /> }, '/')
    expect(screen.getByText('404')).toBeInTheDocument()
    expect(screen.getByRole('heading', { name: 'That page is not here.' })).toBeInTheDocument()
    expect(screen.getByRole('link', { name: 'Back to overview' })).toHaveAttribute('href', '/')
  })
})