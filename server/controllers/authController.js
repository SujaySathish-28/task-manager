const bcrypt = require('bcryptjs')
const User = require('../models/User')
const Session = require('../models/Session')
const { createSession, sessionExpiry, setSessionCookies, clearSessionCookies } = require('../services/sessionService')
const { sendSuccess, createError } = require('../utilities/response')
const { normalizeEmail, validateLogin, validateSignup } = require('../utilities/validation')

const publicUser = (user) => ({ id: user._id, name: user.name, email: user.email, createdAt: user.createdAt, updatedAt: user.updatedAt })
const mobileSession = (user, token) => ({ user: publicUser(user), token, tokenType: 'Bearer', expiresAt: sessionExpiry().toISOString() })
const DUMMY_PASSWORD_HASH = '$2b$12$fbQ4s/.qCEmemt9lwi.cfugTemsuruKJ0ZeuOhtVcHBJHeNmEmfJK'

const csrf = (req, res) => sendSuccess(res, 200, { csrfToken: req.cookies.tm_csrf || null })

const signup = async (req, res, next) => {
  try {
    const validationError = validateSignup(req.body)
    if (validationError) return next(createError(validationError, 422))
    const email = normalizeEmail(req.body.email)
    if (await User.exists({ email })) return next(createError('An account with this email already exists.', 409))
    const passwordHash = await bcrypt.hash(req.body.password, 12)
    const user = await User.create({ name: req.body.name.trim(), email, passwordHash })
    sendSuccess(res, 201, { user: publicUser(user) }, 'Account created. Please log in.')
  } catch (error) {
    if (error.code === 11000) return next(createError('An account with this email already exists.', 409))
    next(error)
  }
}

const login = async (req, res, next) => {
  try {
    const validationError = validateLogin(req.body)
    if (validationError) return next(createError(validationError, 422))
    const user = await User.findOne({ email: normalizeEmail(req.body.email) }).select('+passwordHash')
    const passwordMatches = await bcrypt.compare(req.body.password, user?.passwordHash || DUMMY_PASSWORD_HASH)
    if (!user || !passwordMatches) return next(createError('Invalid email or password.', 401))
    const sessionToken = await createSession(user._id)
    setSessionCookies(res, sessionToken)
    sendSuccess(res, 200, { user: publicUser(user) }, 'Logged in successfully.')
  } catch (error) {
    next(error)
  }
}

const mobileSignup = async (req, res, next) => {
  try {
    const validationError = validateSignup(req.body)
    if (validationError) return next(createError(validationError, 422))
    const email = normalizeEmail(req.body.email)
    if (await User.exists({ email })) return next(createError('An account with this email already exists.', 409))
    const passwordHash = await bcrypt.hash(req.body.password, 12)
    const user = await User.create({ name: req.body.name.trim(), email, passwordHash })
    const token = await createSession(user._id)
    sendSuccess(res, 201, mobileSession(user, token), 'Account created and signed in.')
  } catch (error) {
    if (error.code === 11000) return next(createError('An account with this email already exists.', 409))
    next(error)
  }
}

const mobileLogin = async (req, res, next) => {
  try {
    const validationError = validateLogin(req.body)
    if (validationError) return next(createError(validationError, 422))
    const user = await User.findOne({ email: normalizeEmail(req.body.email) }).select('+passwordHash')
    const passwordMatches = await bcrypt.compare(req.body.password, user?.passwordHash || DUMMY_PASSWORD_HASH)
    if (!user || !passwordMatches) return next(createError('Invalid email or password.', 401))
    const token = await createSession(user._id)
    sendSuccess(res, 200, mobileSession(user, token), 'Logged in successfully.')
  } catch (error) {
    next(error)
  }
}

const me = (req, res) => sendSuccess(res, 200, { user: publicUser(req.user) })

const logout = async (req, res, next) => {
  try {
    if (req.session) await Session.deleteOne({ _id: req.session._id })
    clearSessionCookies(res)
    sendSuccess(res, 200, { user: null }, 'Logged out successfully.')
  } catch (error) {
    next(error)
  }
}

module.exports = { csrf, signup, login, mobileSignup, mobileLogin, me, logout }