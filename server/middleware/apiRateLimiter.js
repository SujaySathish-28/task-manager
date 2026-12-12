const rateLimit = require('express-rate-limit')
const { apiRateLimit } = require('../config/env')

const apiRateLimiter = rateLimit({ windowMs: 15 * 60 * 1000, limit: apiRateLimit, standardHeaders: 'draft-8', legacyHeaders: false, message: { success: false, data: null, error: { message: 'Too many requests. Try again later.' } } })

module.exports = { apiRateLimiter }