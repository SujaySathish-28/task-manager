const express = require('express')
const { csrf, login, logout, me, mobileLogin, mobileSignup, signup } = require('../controllers/authController')
const { requireAuth } = require('../middleware/authMiddleware')
const { ensureCsrfCookie, requireCsrf } = require('../middleware/csrfMiddleware')
const { authRateLimiter } = require('../middleware/rateLimiters')

const router = express.Router()

router.get('/csrf', ensureCsrfCookie, csrf)
router.post('/signup', authRateLimiter, ensureCsrfCookie, requireCsrf, signup)
router.post('/login', authRateLimiter, ensureCsrfCookie, requireCsrf, login)
router.post('/mobile/signup', authRateLimiter, mobileSignup)
router.post('/mobile/login', authRateLimiter, mobileLogin)
router.get('/me', requireAuth, me)
router.post('/mobile/logout', requireAuth, logout)
router.post('/logout', ensureCsrfCookie, requireCsrf, requireAuth, logout)

module.exports = router
