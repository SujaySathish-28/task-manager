import { render, screen, waitFor } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { MemoryRouter } from 'react-router-dom'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import Settings from '../pages/Settings'
import { useAuth } from '../context/useAuth'

vi.mock('../context/useAuth')

const accountService = vi.hoisted(() => ({
  updateProfileName: vi.fn(),
  updateEmail: vi.fn(),
  updatePassword: vi.fn(),
  deleteAccount: vi.fn(),
}))

vi.mock('../services/accountService', () => accountService)

const ok = (data) => ({ data: { success: true, data, error: null, message: 'ok' } })
const fail = (message, status = 422) => ({ response: { data: { success: false, data: null, error: { message } }, status } })

const mockAuth = (overrides = {}) => {
  useAuth.mockReturnValue({
    user: { id: 'u1', name: 'Test profile', email: 'test-profile@example.com', createdAt: '2026-01-15T00:00:00.000Z' },
    loading: false,
    isAuthenticated: true,
    login: vi.fn(),
    logout: vi.fn(),
    updateUser: vi.fn(),
    ...overrides,
  })
}

const renderSettings = () => render(<MemoryRouter><Settings /></MemoryRouter>)

describe('Settings page', () => {
  beforeEach(() => {
    mockAuth()
  })

  it('renders the current profile details', () => {
    renderSettings()
    expect(screen.getByRole('heading', { name: 'Settings' })).toBeInTheDocument()
    expect(screen.getByLabelText('Name')).toHaveValue('Test profile')
    expect(screen.getByText('test-profile@example.com')).toBeInTheDocument()
  })

  it('saves a new display name and updates the session user once', async () => {
    const user = userEvent.setup()
    const updateUser = vi.fn()
    mockAuth({ updateUser })
    accountService.updateProfileName.mockResolvedValue(ok({ user: { id: 'u1', name: 'Renamed User', email: 'test-profile@example.com' } }))

    renderSettings()
    const nameField = screen.getByLabelText('Name')
    await user.clear(nameField)
    await user.type(nameField, 'Renamed User')
    await user.click(screen.getByRole('button', { name: 'Save profile' }))

    await waitFor(() => expect(accountService.updateProfileName).toHaveBeenCalledTimes(1))
    expect(accountService.updateProfileName).toHaveBeenCalledWith('Renamed User')
    expect(updateUser).toHaveBeenCalledWith(expect.objectContaining({ name: 'Renamed User' }))
    expect(await screen.findByText('Profile updated.')).toBeInTheDocument()
  })

  it('rejects a too short name without calling the API', async () => {
    const user = userEvent.setup()
    renderSettings()
    const nameField = screen.getByLabelText('Name')
    await user.clear(nameField)
    await user.type(nameField, 'A')
    await user.click(screen.getByRole('button', { name: 'Save profile' }))

    expect(await screen.findByText('Name must be at least 2 characters.')).toBeInTheDocument()
    expect(accountService.updateProfileName).not.toHaveBeenCalled()
  })

  it('surfaces the server message when the profile update is rejected', async () => {
    const user = userEvent.setup()
    accountService.updateProfileName.mockRejectedValue(fail('Name must be 80 characters or fewer.'))

    renderSettings()
    await user.click(screen.getByRole('button', { name: 'Save profile' }))

    expect(await screen.findByText('Name must be 80 characters or fewer.')).toBeInTheDocument()
  })

  it('updates the email and clears the form on success', async () => {
    const user = userEvent.setup()
    const updateUser = vi.fn()
    mockAuth({ updateUser })
    accountService.updateEmail.mockResolvedValue(ok({ user: { id: 'u1', name: 'Test profile', email: 'new@example.com' } }))

    renderSettings()
    await user.type(screen.getByLabelText('New email'), 'new@example.com')
    await user.type(screen.getByLabelText('Confirm password'), 'StrongPass123')
    await user.click(screen.getByRole('button', { name: 'Update email' }))

    await waitFor(() => expect(accountService.updateEmail).toHaveBeenCalledWith({ email: 'new@example.com', password: 'StrongPass123' }))
    expect(updateUser).toHaveBeenCalledWith(expect.objectContaining({ email: 'new@example.com' }))
    expect(await screen.findByText('Email updated.')).toBeInTheDocument()
    expect(screen.getByLabelText('New email')).toHaveValue('')
  })

  it('shows the wrong password error when the email change is refused', async () => {
    const user = userEvent.setup()
    accountService.updateEmail.mockRejectedValue(fail('Your current password is incorrect.', 403))

    renderSettings()
    await user.type(screen.getByLabelText('New email'), 'new@example.com')
    await user.type(screen.getByLabelText('Confirm password'), 'WrongPass123')
    await user.click(screen.getByRole('button', { name: 'Update email' }))

    expect(await screen.findByText('Your current password is incorrect.')).toBeInTheDocument()
    expect(screen.getByLabelText('New email')).toHaveValue('new@example.com')
  })

  it('changes the password and resets the fields', async () => {
    const user = userEvent.setup()
    accountService.updatePassword.mockResolvedValue(ok({ revokedSessions: true }))

    renderSettings()
    await user.type(screen.getByLabelText('Current password'), 'OldPass123')
    await user.type(screen.getByLabelText('New password'), 'NewPass123')
    await user.type(screen.getByLabelText('Confirm new password'), 'NewPass123')
    await user.click(screen.getByRole('button', { name: 'Update password' }))

    await waitFor(() => expect(accountService.updatePassword).toHaveBeenCalledWith({
      currentPassword: 'OldPass123',
      newPassword: 'NewPass123',
      confirmPassword: 'NewPass123',
    }))
    expect(screen.getByLabelText('New password')).toHaveValue('')
  })

  it('blocks a mismatched password confirmation before calling the API', async () => {
    const user = userEvent.setup()
    renderSettings()

    await user.type(screen.getByLabelText('Current password'), 'OldPass123')
    await user.type(screen.getByLabelText('New password'), 'NewPass123')
    await user.type(screen.getByLabelText('Confirm new password'), 'OtherPass123')
    await user.click(screen.getByRole('button', { name: 'Update password' }))

    expect(await screen.findByText('Passwords do not match.')).toBeInTheDocument()
    expect(accountService.updatePassword).not.toHaveBeenCalled()
  })

  it('requires typing DELETE before the account is deleted', async () => {
    const user = userEvent.setup()
    renderSettings()

    await user.type(screen.getByLabelText('Type DELETE to confirm'), 'delete')
    await user.click(screen.getByRole('button', { name: 'Delete account' }))

    expect(await screen.findByText('Type DELETE to confirm account deletion.')).toBeInTheDocument()
    expect(accountService.deleteAccount).not.toHaveBeenCalled()
  })

  it('deletes the account, signs out, and reports the outcome', async () => {
    const user = userEvent.setup()
    const logout = vi.fn()
    mockAuth({ logout })
    accountService.deleteAccount.mockResolvedValue(ok({ user: null }))

    renderSettings()
    await user.type(screen.getByLabelText('Type DELETE to confirm'), 'DELETE')
    await user.click(screen.getByRole('button', { name: 'Delete account' }))

    await waitFor(() => expect(accountService.deleteAccount).toHaveBeenCalledWith(expect.objectContaining({ confirm: 'DELETE' })))
    await waitFor(() => expect(logout).toHaveBeenCalled())
  })

  it('resets the danger zone when cancel is pressed', async () => {
    const user = userEvent.setup()
    renderSettings()

    const passwordField = screen.getByLabelText('Password confirmation')
    await user.type(passwordField, 'StrongPass123')
    await user.click(screen.getByRole('button', { name: 'Cancel' }))

    expect(passwordField).toHaveValue('')
    expect(accountService.deleteAccount).not.toHaveBeenCalled()
  })
})