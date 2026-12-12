const rateLimit = require('express-rate-limit')
const { voiceRateLimit } = require('../config/env')

const voiceRateLimiter = rateLimit({ windowMs: 60 * 1000, limit: voiceRateLimit, standardHeaders: 'draft-8', legacyHeaders: false, message: { success: false, data: null, error: { message: 'Too many voice commands. Try again shortly.' } } })

module.exports = { voiceRateLimiter }