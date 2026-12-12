const crypto = require('crypto')
const { CSRF_COOKIE } = require('../services/sessionService')
const { createError } = require('../utilities/response')

const ensureCsrfCookie = (req, res, next) => {
  if (!req.cookies[CSRF_COOKIE]) {
    const token = crypto.randomBytes(32).toString('hex')
    req.cookies[CSRF_COOKIE] = token
    const sameSite = process.env.COOKIE_SAME_SITE || 'lax'
    res.cookie(CSRF_COOKIE, token, { httpOnly: false, secure: process.env.NODE_ENV === 'production' || sameSite === 'none', sameSite, path: '/' })
  }
  next()
}

const requireCsrf = (req, res, next) => {
  if (['GET', 'HEAD', 'OPTIONS'].includes(req.method)) return next()
  // Bearer tokens are never attached automatically by a browser, so they are not
  // vulnerable to CSRF. Cookie sessions still require the double-submit token.
  if (/^Bearer\s+\S+\s*$/i.test(req.get('Authorization') || '')) return next()
  const cookieToken = req.cookies[CSRF_COOKIE]
  const headerToken = req.get('X-CSRF-Token')
  if (!cookieToken || !headerToken || cookieToken !== headerToken) return next(createError('CSRF validation failed.', 403))
  next()
}

module.exports = { ensureCsrfCookie, requireCsrf }