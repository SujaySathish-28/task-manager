const mongoose = require('mongoose')
const { createError } = require('./response')

const recurrenceTypes = ['none', 'daily', 'weekly', 'monthly']

const validateReminderId = (id) => {
  if (!mongoose.isValidObjectId(id)) throw createError('Invalid reminder ID.', 400)
}

const parseRemindAt = (value) => {
  if (value === undefined || value === null || value === '') throw createError('remindAt is required.', 422)
  const parsed = new Date(value)
  if (Number.isNaN(parsed.getTime())) throw createError('remindAt must be a valid date.', 422)
  return parsed
}

const normalizeTaskId = (value) => {
  if (value === undefined || value === null || value === '') return null
  if (typeof value !== 'string' || !mongoose.isValidObjectId(value)) throw createError('taskId must be a valid task ID.', 422)
  return value
}

const validateRecurrence = (value) => {
  if (value === undefined || value === null) return { type: 'none', interval: 1 }
  if (typeof value !== 'object' || Array.isArray(value)) throw createError('recurrence must be an object.', 422)
  const type = value.type ?? 'none'
  if (typeof type !== 'string' || !recurrenceTypes.includes(type)) throw createError('recurrence.type must be none, daily, weekly, or monthly.', 422)
  const interval = value.interval ?? 1
  if (!Number.isInteger(interval) || interval < 1 || interval > 365) throw createError('recurrence.interval must be an integer between 1 and 365.', 422)
  return { type, interval: type === 'none' ? 1 : interval }
}

const validateReminderFields = (body, partial = false) => {
  if (!body || typeof body !== 'object' || Array.isArray(body)) throw createError('Reminder payload must be an object.', 422)
  const fields = {}
  if (!partial || body.title !== undefined) {
    if (typeof body.title !== 'string') throw createError('Title must be a string.', 422)
    const title = body.title.trim()
    if (!title || title.length > 160) throw createError('Title is required and must be 160 characters or fewer.', 422)
    fields.title = title
  }
  if (body.notes !== undefined) {
    if (typeof body.notes !== 'string') throw createError('Notes must be a string.', 422)
    const notes = body.notes.trim()
    if (notes.length > 1000) throw createError('Notes must be 1000 characters or fewer.', 422)
    fields.notes = notes
  }
  if (!partial || body.remindAt !== undefined) fields.remindAt = parseRemindAt(body.remindAt)
  if (body.taskId !== undefined) fields.taskId = normalizeTaskId(body.taskId)
  if (body.recurrence !== undefined) fields.recurrence = validateRecurrence(body.recurrence)
  if (body.completed !== undefined) {
    if (typeof body.completed !== 'boolean') throw createError('completed must be true or false.', 422)
    fields.completed = body.completed
  }
  return fields
}

module.exports = { recurrenceTypes, validateReminderId, validateReminderFields }
