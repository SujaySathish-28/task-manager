const express = require('express')
const { createTask, deleteTask, getTask, listTasks, updateTask } = require('../controllers/taskController')
const { requireAuth } = require('../middleware/authMiddleware')
const { ensureCsrfCookie, requireCsrf } = require('../middleware/csrfMiddleware')

const router = express.Router()
router.use(requireAuth, ensureCsrfCookie, requireCsrf)
router.get('/', listTasks)
router.post('/', createTask)
router.get('/:id', getTask)
router.patch('/:id', updateTask)
router.delete('/:id', deleteTask)

module.exports = router