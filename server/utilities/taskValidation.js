const mongoose = require('mongoose')
const { createError } = require('./response')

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
    const title = String(body.title || '').trim()
    if (!title || title.length > 160) throw createError('Title is required and must be 160 characters or fewer.', 422)
    fields.title = title
  }
  if (body.description !== undefined) fields.description = String(body.description).trim()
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

const parseDateFilter = (value, field) => {
  if (!value) return null
  const parsed = new Date(value)
  if (Number.isNaN(parsed.getTime())) throw createError(`${field} must be a valid date.`, 422)
  if (field === 'dateTo' && /^\d{4}-\d{2}-\d{2}$/.test(String(value))) parsed.setHours(23, 59, 59, 999)
  return parsed
}

module.exports = { priorities, statuses, validateTaskId, validateTaskFields, parseDateFilter }