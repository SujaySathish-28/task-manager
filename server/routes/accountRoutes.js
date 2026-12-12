const express = require('express')
const { deleteAccount, updateEmail, updatePassword, updateProfile } = require('../controllers/accountController')
const { requireAuth } = require('../middleware/authMiddleware')
const { ensureCsrfCookie, requireCsrf } = require('../middleware/csrfMiddleware')
const { accountRateLimiter } = require('../middleware/rateLimiters')

const router = express.Router()

router.use(ensureCsrfCookie, requireCsrf, requireAuth, accountRateLimiter)
router.patch('/profile', updateProfile)
router.patch('/email', updateEmail)
router.patch('/password', updatePassword)
router.delete('/', deleteAccount)

module.exports = router