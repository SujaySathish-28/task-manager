const Session = require('../models/Session')
const User = require('../models/User')
const { SESSION_COOKIE, hashToken } = require('../services/sessionService')
const { createError } = require('../utilities/response')

const bearerToken = (req) => {
  const header = req.get('Authorization') || ''
  const match = header.match(/^Bearer\s+(\S+)\s*$/i)
  return match ? match[1] : ''
}

const requireAuth = async (req, res, next) => {
  try {
    const authToken = bearerToken(req)
    const rawToken = authToken || req.cookies[SESSION_COOKIE]
    if (!rawToken) return next(createError('Authentication required.', 401))
    const session = await Session.findOne({ tokenHash: hashToken(rawToken), expiresAt: { $gt: new Date() } })
    if (!session) return next(createError('Authentication required.', 401))
    const user = await User.findById(session.userId)
    if (!user) return next(createError('Authentication required.', 401))
    req.user = user
    req.session = session
    req.authMethod = authToken ? 'bearer' : 'cookie'
    next()
  } catch (error) {
    next(error)
  }
}

module.exports = { requireAuth }