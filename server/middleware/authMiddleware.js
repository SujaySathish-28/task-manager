const Session = require('../models/Session')
const User = require('../models/User')
const { SESSION_COOKIE, hashToken } = require('../services/sessionService')
const { createError } = require('../utilities/response')

const requireAuth = async (req, res, next) => {
  try {
    const rawToken = req.cookies[SESSION_COOKIE]
    if (!rawToken) return next(createError('Authentication required.', 401))
    const session = await Session.findOne({ tokenHash: hashToken(rawToken), expiresAt: { $gt: new Date() } })
    if (!session) return next(createError('Authentication required.', 401))
    const user = await User.findById(session.userId)
    if (!user) return next(createError('Authentication required.', 401))
    req.user = user
    req.session = session
    next()
  } catch (error) {
    next(error)
  }
}

module.exports = { requireAuth }