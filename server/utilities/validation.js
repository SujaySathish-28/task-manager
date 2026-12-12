const emailPattern = /^[^\s@]+@[^\s@]+\.[^\s@]+$/
const passwordMaxBytes = 72

const normalizeEmail = (email) => String(email || '').trim().toLowerCase()
const isString = (value) => typeof value === 'string'
const passwordBytes = (value) => Buffer.byteLength(String(value || ''), 'utf8')

const validatePassword = (password, label = 'Password') => {
  if (!isString(password)) return `${label} must be a string.`
  if (password.length < 8) return `${label} must be at least 8 characters.`
  if (passwordBytes(password) > passwordMaxBytes) return `${label} must be ${passwordMaxBytes} bytes or fewer.`
  return null
}

const validateSignup = ({ name, email, password, confirmPassword }) => {
  if (!isString(name)) return 'Name must be a string.'
  const trimmedName = name.trim()
  if (trimmedName.length < 2) return 'Name must be at least 2 characters.'
  if (trimmedName.length > 80) return 'Name must be 80 characters or fewer.'
  if (!isString(email) || !emailPattern.test(normalizeEmail(email))) return 'Enter a valid email address.'
  const passwordError = validatePassword(password)
  if (passwordError) return passwordError
  if (!isString(confirmPassword) || password !== confirmPassword) return 'Passwords do not match.'
  return null
}

const validateLogin = ({ email, password }) => {
  if (!isString(email) || !emailPattern.test(normalizeEmail(email))) return 'Enter a valid email address.'
  if (!isString(password) || !password) return 'Password is required.'
  return null
}

const validateProfileUpdate = ({ name }) => {
  if (!isString(name)) return 'Name must be a string.'
  const trimmed = name.trim()
  if (trimmed.length < 2) return 'Name must be at least 2 characters.'
  if (trimmed.length > 80) return 'Name must be 80 characters or fewer.'
  return null
}

const validateEmailUpdate = ({ email, password }) => {
  if (!isString(email) || !emailPattern.test(normalizeEmail(email))) return 'Enter a valid email address.'
  if (!isString(password) || !password) return 'Your current password is required.'
  return null
}

const validatePasswordUpdate = ({ currentPassword, newPassword, confirmPassword }) => {
  if (!isString(currentPassword) || !currentPassword) return 'Your current password is required.'
  const passwordError = validatePassword(newPassword, 'New password')
  if (passwordError) return passwordError
  if (!isString(confirmPassword) || newPassword !== confirmPassword) return 'Passwords do not match.'
  if (newPassword === currentPassword) return 'New password must be different from the current password.'
  return null
}

const validateAccountDeletion = ({ password, confirm }) => {
  if (!isString(password) || !password) return 'Your current password is required.'
  if (confirm !== 'DELETE') return 'Type DELETE to confirm account deletion.'
  return null
}

module.exports = {
  normalizeEmail,
  validateSignup,
  validateLogin,
  validateProfileUpdate,
  validateEmailUpdate,
  validatePasswordUpdate,
  validateAccountDeletion,
  passwordMaxBytes,
}
