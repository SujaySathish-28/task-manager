import { useState } from 'react'
import { useNavigate } from 'react-router-dom'
import { FieldMessage, SettingsSection, dangerButtonClass, inputClass, primaryButtonClass, secondaryButtonClass } from '../components/SettingsSection'
import { useAuth } from '../context/useAuth'
import { deleteAccount, updateEmail, updatePassword, updateProfileName } from '../services/accountService'

const messageFromError = (error, fallback) => error.response?.data?.error?.message || fallback

const initialProfile = { name: '' }
const initialEmail = { email: '', password: '' }
const initialPassword = { currentPassword: '', newPassword: '', confirmPassword: '' }
const initialDeletion = { password: '', confirm: '' }

function Settings() {
  const { user, updateUser, logout } = useAuth()
  const navigate = useNavigate()

  const [profile, setProfile] = useState(() => ({ ...initialProfile, name: user.name }))
  const [profileState, setProfileState] = useState({ error: '', success: '', loading: false })

  const [email, setEmail] = useState(initialEmail)
  const [emailState, setEmailState] = useState({ error: '', success: '', loading: false })

  const [password, setPassword] = useState(initialPassword)
  const [passwordState, setPasswordState] = useState({ error: '', success: '', loading: false })

  const [deletion, setDeletion] = useState(initialDeletion)
  const [deletionState, setDeletionState] = useState({ error: '', success: '', loading: false })

  const run = async (setState, request, { onSuccess, fallback }) => {
    setState((previous) => ({ ...previous, error: '', success: '', loading: true }))
    try {
      const response = await request()
      setState((previous) => ({ ...previous, error: '', success: onSuccess, loading: false }))
      return response
    } catch (error) {
      setState((previous) => ({ ...previous, error: messageFromError(error, fallback), success: '', loading: false }))
      return null
    }
  }

  const submitProfile = async (event) => {
    event.preventDefault()
    const name = profile.name.trim()
    if (name.length < 2) return setProfileState({ error: 'Name must be at least 2 characters.', success: '', loading: false })
    const response = await run(setProfileState, () => updateProfileName(name), { onSuccess: 'Profile updated.', fallback: 'Unable to update your profile.' })
    const updatedUser = response?.data?.data?.user
    if (updatedUser) {
      updateUser(updatedUser)
      setProfile({ ...initialProfile, name: updatedUser.name })
    }
  }

  const submitEmail = async (event) => {
    event.preventDefault()
    const response = await run(setEmailState, () => updateEmail(email), { onSuccess: 'Email updated.', fallback: 'Unable to update your email.' })
    const updatedUser = response?.data?.data?.user
    if (updatedUser) {
      updateUser(updatedUser)
      setEmail(initialEmail)
    }
  }

  const submitPassword = async (event) => {
    event.preventDefault()
    if (password.newPassword !== password.confirmPassword) {
      return setPasswordState({ error: 'Passwords do not match.', success: '', loading: false })
    }
    if (password.newPassword.length < 8) {
      return setPasswordState({ error: 'Password must be at least 8 characters.', success: '', loading: false })
    }
    const response = await run(setPasswordState, () => updatePassword(password), { onSuccess: 'Password updated. Other sessions were signed out.', fallback: 'Unable to update your password.' })
    if (response) setPassword(initialPassword)
  }

  const submitDeletion = async (event) => {
    event.preventDefault()
    if (deletion.confirm !== 'DELETE') {
      return setDeletionState({ error: 'Type DELETE to confirm account deletion.', success: '', loading: false })
    }
    const response = await run(setDeletionState, () => deleteAccount(deletion), { onSuccess: 'Account deleted.', fallback: 'Unable to delete your account.' })
    if (!response) return
    await logout()
    navigate('/login', { replace: true, state: { message: 'Your account has been deleted.' } })
  }

  return (
    <section className="mx-auto max-w-3xl px-5 py-12 sm:px-8 lg:px-10 lg:py-16">
      <p className="text-sm font-bold uppercase tracking-[0.16em] text-[#6d9180]">Workspace</p>
      <h1 className="mt-2 text-3xl font-bold tracking-tight">Settings</h1>

      <div className="mt-8 space-y-6">
        <SettingsSection title="Profile" description="Update the display name shown across your workspace.">
          <form onSubmit={submitProfile} className="space-y-4">
            <label className="block text-sm font-semibold" htmlFor="settings-name">
              Name
              <input id="settings-name" type="text" value={profile.name} onChange={(event) => setProfile({ ...profile, name: event.target.value })} className={`mt-2 ${inputClass}`} />
            </label>
            <FieldMessage>{profileState.error}</FieldMessage>
            <FieldMessage tone="success">{profileState.success}</FieldMessage>
            <button type="submit" disabled={profileState.loading} className={primaryButtonClass}>{profileState.loading ? 'Saving...' : 'Save profile'}</button>
          </form>
          <dl className="mt-6 grid gap-4 sm:grid-cols-2">
            <div className="rounded-xl bg-[#f4f7f4] p-4">
              <dt className="text-xs font-bold uppercase tracking-wider text-[#809389]">Email</dt>
              <dd className="mt-1 wrap-break-word text-sm font-semibold">{user.email}</dd>
            </div>
            <div className="rounded-xl bg-[#f4f7f4] p-4">
              <dt className="text-xs font-bold uppercase tracking-wider text-[#809389]">Member since</dt>
              <dd className="mt-1 text-sm font-semibold">{new Date(user.createdAt).toLocaleDateString()}</dd>
            </div>
          </dl>
        </SettingsSection>

        <SettingsSection title="Email address" description="Changing your email also changes the address you sign in with.">
          <form onSubmit={submitEmail} className="space-y-4">
            <label className="block text-sm font-semibold" htmlFor="settings-email">
              New email
              <input id="settings-email" type="email" autoComplete="email" value={email.email} onChange={(event) => setEmail({ ...email, email: event.target.value })} className={`mt-2 ${inputClass}`} />
            </label>
            <label className="block text-sm font-semibold" htmlFor="settings-email-password">
              Confirm password
              <input id="settings-email-password" type="password" autoComplete="current-password" value={email.password} onChange={(event) => setEmail({ ...email, password: event.target.value })} className={`mt-2 ${inputClass}`} />
            </label>
            <FieldMessage>{emailState.error}</FieldMessage>
            <FieldMessage tone="success">{emailState.success}</FieldMessage>
            <button type="submit" disabled={emailState.loading} className={primaryButtonClass}>{emailState.loading ? 'Saving...' : 'Update email'}</button>
          </form>
        </SettingsSection>

        <SettingsSection title="Password" description="Use at least 8 characters. Signing out other sessions is immediate.">
          <form onSubmit={submitPassword} className="space-y-4">
            <label className="block text-sm font-semibold" htmlFor="settings-current-password">
              Current password
              <input id="settings-current-password" type="password" autoComplete="current-password" value={password.currentPassword} onChange={(event) => setPassword({ ...password, currentPassword: event.target.value })} className={`mt-2 ${inputClass}`} />
            </label>
            <label className="block text-sm font-semibold" htmlFor="settings-new-password">
              New password
              <input id="settings-new-password" type="password" autoComplete="new-password" value={password.newPassword} onChange={(event) => setPassword({ ...password, newPassword: event.target.value })} className={`mt-2 ${inputClass}`} />
            </label>
            <label className="block text-sm font-semibold" htmlFor="settings-confirm-password">
              Confirm new password
              <input id="settings-confirm-password" type="password" autoComplete="new-password" value={password.confirmPassword} onChange={(event) => setPassword({ ...password, confirmPassword: event.target.value })} className={`mt-2 ${inputClass}`} />
            </label>
            <FieldMessage>{passwordState.error}</FieldMessage>
            <FieldMessage tone="success">{passwordState.success}</FieldMessage>
            <button type="submit" disabled={passwordState.loading} className={primaryButtonClass}>{passwordState.loading ? 'Saving...' : 'Update password'}</button>
          </form>
        </SettingsSection>

        <SettingsSection title="Danger zone" description="Deleting your account permanently removes your tasks, lists, and sessions. This cannot be undone." tone="danger">
          <form onSubmit={submitDeletion} className="space-y-4">
            <label className="block text-sm font-semibold" htmlFor="settings-delete-password">
              Password confirmation
              <input id="settings-delete-password" type="password" autoComplete="current-password" value={deletion.password} onChange={(event) => setDeletion({ ...deletion, password: event.target.value })} className={`mt-2 ${inputClass}`} />
            </label>
            <label className="block text-sm font-semibold" htmlFor="settings-delete-confirm">
              Type DELETE to confirm
              <input id="settings-delete-confirm" type="text" value={deletion.confirm} onChange={(event) => setDeletion({ ...deletion, confirm: event.target.value })} className={`mt-2 ${inputClass}`} />
            </label>
            <FieldMessage>{deletionState.error}</FieldMessage>
            <FieldMessage tone="success">{deletionState.success}</FieldMessage>
            <div className="flex flex-wrap gap-3">
              <button type="submit" disabled={deletionState.loading} className={dangerButtonClass}>{deletionState.loading ? 'Deleting...' : 'Delete account'}</button>
              <button type="button" className={secondaryButtonClass} onClick={() => { setDeletion(initialDeletion); setDeletionState({ error: '', success: '', loading: false }) }}>Cancel</button>
            </div>
          </form>
        </SettingsSection>
      </div>
    </section>
  )
}

export default Settings