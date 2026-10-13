const rateLimit = require('express-rate-limit')

const voiceRateLimiter = rateLimit({ windowMs: 60 * 1000, limit: 30, standardHeaders: 'draft-8', legacyHeaders: false, message: { success: false, data: null, error: { message: 'Too many voice commands. Try again shortly.' } } })

module.exports = { voiceRateLimiter }