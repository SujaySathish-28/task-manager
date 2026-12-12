const express = require('express')
const { requireAuth } = require('../middleware/authMiddleware')
const { ensureCsrfCookie, requireCsrf } = require('../middleware/csrfMiddleware')
const { createTodoItem, createTodoList, deleteTodoItem, deleteTodoList, getTodoList, listTodoLists, updateTodoItem, updateTodoList } = require('../controllers/todoController')

const router = express.Router()
router.use(requireAuth, ensureCsrfCookie, requireCsrf)
router.get('/', listTodoLists)
router.post('/', createTodoList)
router.get('/:id', getTodoList)
router.patch('/:id', updateTodoList)
router.delete('/:id', deleteTodoList)
router.post('/:listId/items', createTodoItem)
router.patch('/:listId/items/:itemId', updateTodoItem)
router.delete('/:listId/items/:itemId', deleteTodoItem)

module.exports = router