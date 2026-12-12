const mongoose = require('mongoose')
const { createError } = require('./response')

const validateId = (id, label) => {
  if (!mongoose.isValidObjectId(id)) throw createError(`Invalid ${label} ID.`, 400)
}

const validateListFields = (body, partial = false) => {
  const fields = {}
  if (!partial || body.name !== undefined) {
    if (typeof body.name !== 'string') throw createError('List name must be a string.', 422)
    const name = body.name.trim()
    if (!name) throw createError('List name is required.', 422)
    if (name.length > 100) throw createError('List name must be 100 characters or fewer.', 422)
    fields.name = name
  }
  return fields
}

const validateItemFields = (body, partial = false) => {
  const fields = {}
  if (!partial || body.title !== undefined) {
    if (typeof body.title !== 'string') throw createError('Item title must be a string.', 422)
    const title = body.title.trim()
    if (!title) throw createError('Item title is required.', 422)
    if (title.length > 200) throw createError('Item title must be 200 characters or fewer.', 422)
    fields.title = title
  }
  if (body.isCompleted !== undefined) {
    if (typeof body.isCompleted !== 'boolean') throw createError('isCompleted must be a boolean.', 422)
    fields.isCompleted = body.isCompleted
  }
  return fields
}

module.exports = { validateId, validateListFields, validateItemFields }