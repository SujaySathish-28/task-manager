const mongoose = require('mongoose')
const { createError } = require('./response')
const { dayRangeForDate, isValidTimeZone } = require('./timezone')

const priorities = ['Low', 'Medium', 'High']
const statuses = ['Pending', 'In Progress', 'Completed']

const validateTaskId = (id) => {
  if (!mongoose.isValidObjectId(id)) throw createError('Invalid task ID.', 400)
}

const parseDueDate = (value) => {
  if (value === undefined || value === null || value === '') return null
  const parsed = new Date(value)
  if (Number.isNaN(parsed.getTime())) throw createError('dueDateTime must be a valid date.', 422)
  return parsed
}

const validateTaskFields = (body, partial = false) => {
  const fields = {}
  if (!partial || body.title !== undefined) {
    if (typeof body.title !== 'string') throw createError('Title must be a string.', 422)
    const title = body.title.trim()
    if (!title || title.length > 160) throw createError('Title is required and must be 160 characters or fewer.', 422)
    fields.title = title
  }
  if (body.description !== undefined) {
    if (typeof body.description !== 'string') throw createError('Description must be a string.', 422)
    const description = body.description.trim()
    if (description.length > 2000) throw createError('Description must be 2000 characters or fewer.', 422)
    fields.description = description
  }
  if (body.dueDateTime !== undefined) fields.dueDateTime = parseDueDate(body.dueDateTime)
  if (body.priority !== undefined) {
    if (!priorities.includes(body.priority)) throw createError('Priority must be Low, Medium, or High.', 422)
    fields.priority = body.priority
  }
  if (body.status !== undefined) {
    if (!statuses.includes(body.status)) throw createError('Status must be Pending, In Progress, or Completed.', 422)
    fields.status = body.status
  }
  return fields
}

const parseDateFilter = (value, field, timeZone) => {
  if (!value) return null
  if (timeZone !== undefined && timeZone !== null && timeZone !== '' && !isValidTimeZone(timeZone)) throw createError('timezone must be a valid IANA timezone.', 422)
  const dateOnly = /^\d{4}-\d{2}-\d{2}$/.test(String(value))
  if (dateOnly) {
    const range = dayRangeForDate(value, timeZone)
    return field === 'dateTo' ? range.end : range.start
  }
  const parsed = new Date(value)
  if (Number.isNaN(parsed.getTime())) throw createError(`${field} must be a valid date.`, 422)
  return parsed
}

const escapeRegex = (value) => String(value).replace(/[.*+?^${}()|[\]\\]/g, '\\$&')

const validateDateRange = (from, to) => {
  if (from && to && from > to) throw createError('dateFrom must be on or before dateTo.', 422)
}

module.exports = { priorities, statuses, validateTaskId, validateTaskFields, parseDateFilter, escapeRegex, validateDateRange }