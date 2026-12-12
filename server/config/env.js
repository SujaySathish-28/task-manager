require('dotenv').config()

const nodeEnv = (process.env.NODE_ENV || 'development').trim().toLowerCase()
const positiveInteger = (value, fallback) => {
  const parsed = Number.parseInt(value, 10)
  return Number.isFinite(parsed) && parsed > 0 ? parsed : fallback
}
const allowedSameSite = ['lax', 'strict', 'none']
const cookieSameSite = allowedSameSite.includes((process.env.COOKIE_SAME_SITE || '').trim().toLowerCase())
  ? process.env.COOKIE_SAME_SITE.trim().toLowerCase()
  : 'lax'

if (nodeEnv === 'production' && (!process.env.AUTH_SECRET || process.env.AUTH_SECRET.length < 32)) throw new Error('AUTH_SECRET must be at least 32 characters in production.')
if (process.env.AUTH_SECRET && process.env.AUTH_SECRET.length < 16) throw new Error('AUTH_SECRET must be at least 16 characters.')

const trustProxyValue = process.env.TRUST_PROXY
const trustProxy = trustProxyValue === undefined || trustProxyValue === ''
  ? false
  : /^\d+$/.test(trustProxyValue) ? Number(trustProxyValue) : trustProxyValue

module.exports = {
  port: positiveInteger(process.env.PORT, 5000),
  mongoUri: process.env.MONGODB_URI || 'mongodb://127.0.0.1:27017/task-manager',
  clientUrl: process.env.CLIENT_URL || 'http://localhost:5173',
  authSecret: process.env.AUTH_SECRET || 'development-only-auth-secret',
  nodeEnv,
  cookieSameSite,
  trustProxy,
  sessionDays: positiveInteger(process.env.SESSION_DAYS, 7),
  aiProvider: process.env.AI_PROVIDER || '',
  aiApiKey: process.env.AI_API_KEY || '',
  aiApiUrl: process.env.AI_API_URL || '',
  aiModel: process.env.AI_MODEL || '',
  authRateLimit: positiveInteger(process.env.AUTH_RATE_LIMIT, 10),
  apiRateLimit: positiveInteger(process.env.API_RATE_LIMIT, 300),
  voiceRateLimit: positiveInteger(process.env.VOICE_RATE_LIMIT, 30),
  accountRateLimit: positiveInteger(process.env.ACCOUNT_RATE_LIMIT, 60),
}