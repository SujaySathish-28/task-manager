require('dotenv').config()

const nodeEnv = process.env.NODE_ENV || 'development'
if (nodeEnv === 'production' && (!process.env.AUTH_SECRET || process.env.AUTH_SECRET.length < 32)) throw new Error('AUTH_SECRET must be at least 32 characters in production.')

module.exports = {
  port: Number(process.env.PORT) || 5000,
  mongoUri: process.env.MONGODB_URI || 'mongodb://127.0.0.1:27017/task-manager',
  clientUrl: process.env.CLIENT_URL || 'http://localhost:5173',
  authSecret: process.env.AUTH_SECRET || 'development-only-auth-secret',
  nodeEnv,
  cookieSameSite: process.env.COOKIE_SAME_SITE || 'lax',
  sessionDays: Number(process.env.SESSION_DAYS) || 7,
  aiProvider: process.env.AI_PROVIDER || '',
  aiApiKey: process.env.AI_API_KEY || '',
  aiApiUrl: process.env.AI_API_URL || '',
  aiModel: process.env.AI_MODEL || '',
}