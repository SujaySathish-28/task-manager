const crypto = require('crypto')
const Session = require('../models/Session')
const { authSecret, cookieSameSite, nodeEnv, sessionDays } = require('../config/env')

const SESSION_COOKIE = 'tm_session'
const CSRF_COOKIE = 'tm_csrf'

const hashToken = (token) => crypto.createHmac('sha256', authSecret).update(token).digest('hex')
const newToken = () => crypto.randomBytes(32).toString('hex')

const cookieOptions = (httpOnly) => ({
  httpOnly,
  secure: nodeEnv === 'production' || cookieSameSite === 'none',
  sameSite: cookieSameSite,
  path: '/',
  maxAge: sessionDays * 24 * 60 * 60 * 1000,
})

const sessionExpiry = () => new Date(Date.now() + sessionDays * 24 * 60 * 60 * 1000)

const createSession = async (userId) => {
  const rawToken = newToken()
  await Session.create({ userId, tokenHash: hashToken(rawToken), expiresAt: sessionExpiry() })
  return rawToken
}

const setSessionCookies = (res, sessionToken) => {
  res.cookie(SESSION_COOKIE, sessionToken, cookieOptions(true))
  res.cookie(CSRF_COOKIE, newToken(), cookieOptions(false))
}

const clearSessionCookies = (res) => {
  const options = { ...cookieOptions(false), maxAge: 0 }
  res.clearCookie(SESSION_COOKIE, { ...options, httpOnly: true })
  res.clearCookie(CSRF_COOKIE, options)
}

module.exports = { SESSION_COOKIE, CSRF_COOKIE, hashToken, sessionExpiry, createSession, setSessionCookies, clearSessionCookies }