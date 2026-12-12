const express = require('express')
const { listReminders, createReminder, getReminder, updateReminder, deleteReminder } = require('../controllers/reminderController')
const { requireAuth } = require('../middleware/authMiddleware')
const { ensureCsrfCookie, requireCsrf } = require('../middleware/csrfMiddleware')

const router = express.Router()
router.use(requireAuth, ensureCsrfCookie, requireCsrf)
router.get('/', listReminders)
router.post('/', createReminder)
router.get('/:id', getReminder)
router.patch('/:id', updateReminder)
router.delete('/:id', deleteReminder)

module.exports = router
