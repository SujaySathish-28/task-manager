const User = require('../models/User')
const accountService = require('../services/accountService')
const { clearSessionCookies } = require('../services/sessionService')
const { sendSuccess, createError } = require('../utilities/response')
const {
  normalizeEmail,
  validateProfileUpdate,
  validateEmailUpdate,
  validatePasswordUpdate,
  validateAccountDeletion,
} = require('../utilities/validation')

const publicUser = (user) => ({ id: user._id, name: user.name, email: user.email, createdAt: user.createdAt, updatedAt: user.updatedAt })

const handleDuplicateEmail = (error, next) => {
  if (error?.code === 11000) return next(createError('An account with this email already exists.', 409))
  return next(error)
}

const updateProfile = async (req, res, next) => {
  try {
    const validationError = validateProfileUpdate(req.body)
    if (validationError) return next(createError(validationError, 422))
    const user = await accountService.updateName(req.user, req.body.name)
    return sendSuccess(res, 200, { user: publicUser(user) }, 'Profile updated.')
  } catch (error) {
    return next(error)
  }
}

const updateEmail = async (req, res, next) => {
  try {
    const validationError = validateEmailUpdate(req.body)
    if (validationError) return next(createError(validationError, 422))
    const email = normalizeEmail(req.body.email)
    if (email === req.user.email) return next(createError('That is already your email address.', 422))
    if (!(await accountService.verifyPassword(req.user, req.body.password))) return next(createError('Your current password is incorrect.', 403))
    if (await User.exists({ email, _id: { $ne: req.user._id } })) return next(createError('An account with this email already exists.', 409))
    const user = await accountService.updateEmail(req.user, email)
    return sendSuccess(res, 200, { user: publicUser(user) }, 'Email updated.')
  } catch (error) {
    return handleDuplicateEmail(error, next)
  }
}

const updatePassword = async (req, res, next) => {
  try {
    const validationError = validatePasswordUpdate(req.body)
    if (validationError) return next(createError(validationError, 422))
    if (!(await accountService.verifyPassword(req.user, req.body.currentPassword))) return next(createError('Your current password is incorrect.', 403))
    const passwordHash = await accountService.hashPassword(req.body.newPassword)
    await accountService.updatePasswordHash(req.user, passwordHash)
    await accountService.revokeOtherSessions(req.user._id, req.session._id)
    return sendSuccess(res, 200, { revokedSessions: true }, 'Password updated. Other sessions were signed out.')
  } catch (error) {
    return next(error)
  }
}

const deleteAccount = async (req, res, next) => {
  try {
    const validationError = validateAccountDeletion(req.body)
    if (validationError) return next(createError(validationError, 422))
    if (!(await accountService.verifyPassword(req.user, req.body.password))) return next(createError('Your current password is incorrect.', 403))
    await accountService.deleteAccountData(req.user._id)
    clearSessionCookies(res)
    return sendSuccess(res, 200, { user: null }, 'Account deleted.')
  } catch (error) {
    return next(error)
  }
}

module.exports = { updateProfile, updateEmail, updatePassword, deleteAccount }