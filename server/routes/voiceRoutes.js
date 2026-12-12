const express = require('express')
const { requireAuth } = require('../middleware/authMiddleware')
const { ensureCsrfCookie, requireCsrf } = require('../middleware/csrfMiddleware')
const { command } = require('../controllers/voiceController')
const { voiceRateLimiter } = require('../middleware/voiceRateLimiter')

const router = express.Router()
router.post('/command', requireAuth, ensureCsrfCookie, requireCsrf, voiceRateLimiter, command)

module.exports = router