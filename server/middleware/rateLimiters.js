const rateLimit = require('express-rate-limit')

const authRateLimiter = rateLimit({ windowMs: 15 * 60 * 1000, limit: 10, standardHeaders: 'draft-8', legacyHeaders: false, message: { success: false, data: null, error: { message: 'Too many authentication attempts. Try again later.' } } })

module.exports = { authRateLimiter }