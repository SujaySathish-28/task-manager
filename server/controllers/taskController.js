const Task = require('../models/Task')
const { sendSuccess, createError } = require('../utilities/response')
const { escapeRegex, parseDateFilter, priorities, statuses, validateDateRange, validateTaskFields, validateTaskId } = require('../utilities/taskValidation')

const publicTask = (task) => task.toObject ? task.toObject() : task

const listTasks = async (req, res, next) => {
  try {
    const { status, priority, search, dateFrom, dateTo } = req.query
    if (status && !statuses.includes(status)) return next(createError('Invalid status filter.', 422))
    if (priority && !priorities.includes(priority)) return next(createError('Invalid priority filter.', 422))
    const query = { userId: req.user._id }
    if (status) query.status = status
    if (priority) query.priority = priority
    if (search) {
      const pattern = new RegExp(escapeRegex(String(search).trim()), 'i')
      query.$or = [{ title: pattern }, { description: pattern }]
    }
    const from = parseDateFilter(dateFrom, 'dateFrom', req.query.timezone)
    const to = parseDateFilter(dateTo, 'dateTo', req.query.timezone)
    validateDateRange(from, to)
    if (from || to) query.dueDateTime = { ...(from && { $gte: from }), ...(to && { $lte: to }) }
    const page = Math.max(Number.parseInt(req.query.page, 10) || 1, 1)
    const limit = Math.min(Math.max(Number.parseInt(req.query.limit, 10) || 20, 1), 100)
    const [tasks, total] = await Promise.all([Task.find(query).sort({ dueDateTime: 1, createdAt: -1 }).skip((page - 1) * limit).limit(limit), Task.countDocuments(query)])
    sendSuccess(res, 200, { tasks: tasks.map(publicTask), pagination: { page, limit, total, pages: Math.ceil(total / limit) } })
  } catch (error) { next(error) }
}

const createTask = async (req, res, next) => {
  try {
    const fields = validateTaskFields(req.body)
    const task = await Task.create({ ...fields, userId: req.user._id })
    sendSuccess(res, 201, { task: publicTask(task) }, 'Task created.')
  } catch (error) { next(error) }
}

const getTask = async (req, res, next) => {
  try {
    validateTaskId(req.params.id)
    const task = await Task.findOne({ _id: req.params.id, userId: req.user._id })
    if (!task) return next(createError('Task not found.', 404))
    sendSuccess(res, 200, { task: publicTask(task) })
  } catch (error) { next(error) }
}

const updateTask = async (req, res, next) => {
  try {
    validateTaskId(req.params.id)
    const fields = validateTaskFields(req.body, true)
    if (!Object.keys(fields).length) return next(createError('Provide at least one task field to update.', 422))
    const task = await Task.findOneAndUpdate({ _id: req.params.id, userId: req.user._id }, fields, { returnDocument: 'after', runValidators: true })
    if (!task) return next(createError('Task not found.', 404))
    sendSuccess(res, 200, { task: publicTask(task) }, 'Task updated.')
  } catch (error) { next(error) }
}

const deleteTask = async (req, res, next) => {
  try {
    validateTaskId(req.params.id)
    const task = await Task.findOneAndDelete({ _id: req.params.id, userId: req.user._id })
    if (!task) return next(createError('Task not found.', 404))
    sendSuccess(res, 200, { task: publicTask(task) }, 'Task deleted.')
  } catch (error) { next(error) }
}

module.exports = { listTasks, createTask, getTask, updateTask, deleteTask }