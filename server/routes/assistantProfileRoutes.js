const express = require('express')
const { getProfile, updateProfile } = require('../controllers/assistantProfileController')
const { requireAuth } = require('../middleware/authMiddleware')
const { ensureCsrfCookie, requireCsrf } = require('../middleware/csrfMiddleware')
const { accountRateLimiter } = require('../middleware/rateLimiters')

const router = express.Router()

router.use(requireAuth, ensureCsrfCookie, requireCsrf, accountRateLimiter)
router.get('/profile', getProfile)
router.patch('/profile', updateProfile)

module.exports = router
