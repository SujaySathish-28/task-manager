const Reminder = require('../models/Reminder')
const Task = require('../models/Task')
const mongoose = require('mongoose')
const { sendSuccess, createError } = require('../utilities/response')
const { validateReminderFields, validateReminderId } = require('../utilities/reminderValidation')
const { escapeRegex } = require('../utilities/taskValidation')

const publicReminder = (reminder) => {
  const doc = reminder.toObject ? reminder.toObject() : reminder
  return {
    ...doc,
    id: String(doc._id || doc.id),
    taskId: doc.taskId ? String(doc.taskId) : null,
  }
}

const assertTaskOwnership = async (userId, taskId) => {
  if (!taskId) return null
  const task = await Task.findOne({ _id: taskId, userId })
  if (!task) throw createError('Associated task was not found.', 404)
  return taskId
}

const listReminders = async (req, res, next) => {
  try {
    const { completed, taskId, search, from, to, upcoming } = req.query
    const query = { userId: req.user._id }
    if (completed !== undefined) {
      if (!['true', 'false'].includes(String(completed))) return next(createError('completed must be true or false.', 422))
      query.completed = String(completed) === 'true'
    }
    if (taskId !== undefined) {
      if (typeof taskId !== 'string' || !mongoose.isValidObjectId(taskId)) return next(createError('taskId must be a valid task ID.', 422))
      await assertTaskOwnership(req.user._id, taskId)
      query.taskId = taskId
    }
    if (search) {
      const pattern = new RegExp(escapeRegex(String(search).trim()), 'i')
      query.$or = [{ title: pattern }, { notes: pattern }]
    }
    if (upcoming === 'true') query.remindAt = { ...(query.remindAt || {}), $gte: new Date() }
    const fromDate = from ? new Date(from) : null
    const toDate = to ? new Date(to) : null
    if (from && Number.isNaN(fromDate.getTime())) return next(createError('from must be a valid date.', 422))
    if (to && Number.isNaN(toDate.getTime())) return next(createError('to must be a valid date.', 422))
    if (fromDate || toDate) query.remindAt = { ...(query.remindAt || {}), ...(fromDate && { $gte: fromDate }), ...(toDate && { $lte: toDate }) }
    const page = Math.max(Number.parseInt(req.query.page, 10) || 1, 1)
    const limit = Math.min(Math.max(Number.parseInt(req.query.limit, 10) || 50, 1), 100)
    const [reminders, total] = await Promise.all([
      Reminder.find(query).sort({ remindAt: 1, createdAt: -1 }).skip((page - 1) * limit).limit(limit),
      Reminder.countDocuments(query),
    ])
    sendSuccess(res, 200, { reminders: reminders.map(publicReminder), pagination: { page, limit, total, pages: Math.ceil(total / limit) } })
  } catch (error) { next(error) }
}

const createReminder = async (req, res, next) => {
  try {
    const fields = validateReminderFields(req.body)
    await assertTaskOwnership(req.user._id, fields.taskId)
    const reminder = await Reminder.create({ ...fields, userId: req.user._id, completed: false, completedAt: null })
    sendSuccess(res, 201, { reminder: publicReminder(reminder) }, 'Reminder created.')
  } catch (error) { next(error) }
}

const getReminder = async (req, res, next) => {
  try {
    validateReminderId(req.params.id)
    const reminder = await Reminder.findOne({ _id: req.params.id, userId: req.user._id })
    if (!reminder) return next(createError('Reminder not found.', 404))
    sendSuccess(res, 200, { reminder: publicReminder(reminder) })
  } catch (error) { next(error) }
}

const updateReminder = async (req, res, next) => {
  try {
    validateReminderId(req.params.id)
    const fields = validateReminderFields(req.body, true)
    if (!Object.keys(fields).length) return next(createError('Provide at least one reminder field to update.', 422))
    if (fields.taskId !== undefined) await assertTaskOwnership(req.user._id, fields.taskId)
    if (fields.completed === true) fields.completedAt = new Date()
    if (fields.completed === false) fields.completedAt = null
    const reminder = await Reminder.findOneAndUpdate({ _id: req.params.id, userId: req.user._id }, fields, { returnDocument: 'after', runValidators: true })
    if (!reminder) return next(createError('Reminder not found.', 404))
    sendSuccess(res, 200, { reminder: publicReminder(reminder) }, 'Reminder updated.')
  } catch (error) { next(error) }
}

const deleteReminder = async (req, res, next) => {
  try {
    validateReminderId(req.params.id)
    const reminder = await Reminder.findOneAndDelete({ _id: req.params.id, userId: req.user._id })
    if (!reminder) return next(createError('Reminder not found.', 404))
    sendSuccess(res, 200, { reminder: publicReminder(reminder) }, 'Reminder deleted.')
  } catch (error) { next(error) }
}

module.exports = { listReminders, createReminder, getReminder, updateReminder, deleteReminder, publicReminder }
