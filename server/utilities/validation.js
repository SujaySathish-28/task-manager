const emailPattern = /^[^\s@]+@[^\s@]+\.[^\s@]+$/

const normalizeEmail = (email) => String(email || '').trim().toLowerCase()

const validateSignup = ({ name, email, password, confirmPassword }) => {
  const normalizedEmail = normalizeEmail(email)
  if (!String(name || '').trim() || String(name).trim().length < 2) return 'Name must be at least 2 characters.'
  if (!emailPattern.test(normalizedEmail)) return 'Enter a valid email address.'
  if (String(password || '').length < 8) return 'Password must be at least 8 characters.'
  if (password !== confirmPassword) return 'Passwords do not match.'
  return null
}

const validateLogin = ({ email, password }) => {
  if (!emailPattern.test(normalizeEmail(email))) return 'Enter a valid email address.'
  if (!password) return 'Password is required.'
  return null
}

module.exports = { normalizeEmail, validateSignup, validateLogin }