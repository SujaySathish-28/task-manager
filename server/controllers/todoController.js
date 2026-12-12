const TodoItem = require('../models/TodoItem')
const TodoList = require('../models/TodoList')
const { createError, sendSuccess } = require('../utilities/response')
const { validateId, validateItemFields, validateListFields } = require('../utilities/todoValidation')

const publicDocument = (document) => document.toObject ? document.toObject() : document

const withProgress = async (list, userId) => {
  const items = await TodoItem.find({ listId: list._id, userId }).sort({ createdAt: 1 })
  const completedCount = items.filter((item) => item.isCompleted).length
  return { list: publicDocument(list), items: items.map(publicDocument), progress: { completed: completedCount, total: items.length } }
}

const listTodoLists = async (req, res, next) => {
  try {
    const lists = await TodoList.find({ userId: req.user._id }).sort({ createdAt: -1 })
    const counts = await TodoItem.aggregate([{ $match: { userId: req.user._id, listId: { $in: lists.map((list) => list._id) } } }, { $group: { _id: '$listId', total: { $sum: 1 }, completed: { $sum: { $cond: ['$isCompleted', 1, 0] } } } }])
    const countMap = new Map(counts.map((count) => [String(count._id), count]))
    sendSuccess(res, 200, { lists: lists.map((list) => ({ ...publicDocument(list), progress: countMap.get(String(list._id)) ? { completed: countMap.get(String(list._id)).completed, total: countMap.get(String(list._id)).total } : { completed: 0, total: 0 } })) })
  } catch (error) { next(error) }
}

const createTodoList = async (req, res, next) => {
  try {
    const list = await TodoList.create({ ...validateListFields(req.body), userId: req.user._id })
    sendSuccess(res, 201, { list: { ...publicDocument(list), progress: { completed: 0, total: 0 } } }, 'To-Do list created.')
  } catch (error) { next(error) }
}

const getTodoList = async (req, res, next) => {
  try {
    validateId(req.params.id, 'list')
    const list = await TodoList.findOne({ _id: req.params.id, userId: req.user._id })
    if (!list) return next(createError('To-Do list not found.', 404))
    sendSuccess(res, 200, await withProgress(list, req.user._id))
  } catch (error) { next(error) }
}

const updateTodoList = async (req, res, next) => {
  try {
    validateId(req.params.id, 'list')
    const fields = validateListFields(req.body, true)
    if (!Object.keys(fields).length) return next(createError('Provide a list name to update.', 422))
    const list = await TodoList.findOneAndUpdate({ _id: req.params.id, userId: req.user._id }, fields, { returnDocument: 'after', runValidators: true })
    if (!list) return next(createError('To-Do list not found.', 404))
    const detail = await withProgress(list, req.user._id)
    sendSuccess(res, 200, detail, 'To-Do list renamed.')
  } catch (error) { next(error) }
}

const deleteTodoList = async (req, res, next) => {
  try {
    validateId(req.params.id, 'list')
    const list = await TodoList.findOne({ _id: req.params.id, userId: req.user._id })
    if (!list) return next(createError('To-Do list not found.', 404))
    await TodoItem.deleteMany({ listId: list._id, userId: req.user._id })
    await TodoList.deleteOne({ _id: list._id, userId: req.user._id })
    sendSuccess(res, 200, { list: publicDocument(list) }, 'To-Do list deleted.')
  } catch (error) { next(error) }
}

const createTodoItem = async (req, res, next) => {
  try {
    validateId(req.params.listId, 'list')
    const list = await TodoList.findOne({ _id: req.params.listId, userId: req.user._id })
    if (!list) return next(createError('To-Do list not found.', 404))
    const item = await TodoItem.create({ ...validateItemFields(req.body), listId: list._id, userId: req.user._id })
    sendSuccess(res, 201, { item: publicDocument(item) }, 'To-Do item added.')
  } catch (error) { next(error) }
}

const updateTodoItem = async (req, res, next) => {
  try {
    validateId(req.params.listId, 'list')
    validateId(req.params.itemId, 'item')
    const list = await TodoList.findOne({ _id: req.params.listId, userId: req.user._id })
    if (!list) return next(createError('To-Do list not found.', 404))
    const fields = validateItemFields(req.body, true)
    if (!Object.keys(fields).length) return next(createError('Provide an item title or completion state to update.', 422))
    const item = await TodoItem.findOneAndUpdate({ _id: req.params.itemId, listId: list._id, userId: req.user._id }, fields, { returnDocument: 'after', runValidators: true })
    if (!item) return next(createError('To-Do item not found.', 404))
    sendSuccess(res, 200, { item: publicDocument(item) }, 'To-Do item updated.')
  } catch (error) { next(error) }
}

const deleteTodoItem = async (req, res, next) => {
  try {
    validateId(req.params.listId, 'list')
    validateId(req.params.itemId, 'item')
    const item = await TodoItem.findOneAndDelete({ _id: req.params.itemId, listId: req.params.listId, userId: req.user._id })
    if (!item) return next(createError('To-Do item not found.', 404))
    sendSuccess(res, 200, { item: publicDocument(item) }, 'To-Do item deleted.')
  } catch (error) { next(error) }
}

module.exports = { listTodoLists, createTodoList, getTodoList, updateTodoList, deleteTodoList, createTodoItem, updateTodoItem, deleteTodoItem }