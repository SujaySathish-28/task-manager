const express = require('express')
const { csrf, login, logout, me, signup } = require('../controllers/authController')
const { requireAuth } = require('../middleware/authMiddleware')
const { ensureCsrfCookie, requireCsrf } = require('../middleware/csrfMiddleware')
const { authRateLimiter } = require('../middleware/rateLimiters')

const router = express.Router()
router.use(ensureCsrfCookie, requireCsrf)
router.get('/csrf', csrf)
router.post('/signup', authRateLimiter, signup)
router.post('/login', authRateLimiter, login)
router.get('/me', requireAuth, me)
router.post('/logout', requireAuth, logout)

module.exports = router