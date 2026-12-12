const rateLimit = require('express-rate-limit')
const { accountRateLimit, authRateLimit } = require('../config/env')

const reject = (message) => ({ success: false, data: null, error: { message } })

const authRateLimiter = rateLimit({ windowMs: 15 * 60 * 1000, limit: authRateLimit, standardHeaders: 'draft-8', legacyHeaders: false, message: reject('Too many authentication attempts. Try again later.') })

const accountRateLimiter = rateLimit({ windowMs: 15 * 60 * 1000, limit: accountRateLimit, standardHeaders: 'draft-8', legacyHeaders: false, message: reject('Too many account changes. Try again later.') })

module.exports = { authRateLimiter, accountRateLimiter }