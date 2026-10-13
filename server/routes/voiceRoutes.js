const express = require('express')
const { requireAuth } = require('../middleware/authMiddleware')
const { command } = require('../controllers/voiceController')
const { voiceRateLimiter } = require('../middleware/voiceRateLimiter')

const router = express.Router()
router.post('/command', requireAuth, voiceRateLimiter, command)

module.exports = router