const { createError } = require('./response')
const { priorities, statuses } = require('./taskValidation')

const actions = ['create_task', 'list_tasks', 'get_task', 'update_task', 'complete_task', 'delete_task', 'create_todo_list', 'list_todo_lists', 'rename_todo_list', 'delete_todo_list', 'add_todo_item', 'update_todo_item', 'complete_todo_item', 'delete_todo_item', 'list_todo_items']
const targets = ['task', 'todo_list', 'todo_lists', 'todo_item', 'tasks', 'todo_items']
const actionTargets = { create_task: ['task'], list_tasks: ['tasks'], get_task: ['task'], update_task: ['task'], complete_task: ['task'], delete_task: ['task'], create_todo_list: ['todo_list'], list_todo_lists: ['todo_lists'], rename_todo_list: ['todo_list'], delete_todo_list: ['todo_list'], add_todo_item: ['todo_item'], update_todo_item: ['todo_item'], complete_todo_item: ['todo_item'], delete_todo_item: ['todo_item'], list_todo_items: ['todo_items'] }
const taskActions = new Set(['create_task', 'list_tasks', 'get_task', 'update_task', 'complete_task', 'delete_task'])
const objectIdPattern = /^[a-f\d]{24}$/i

const optionalString = (value, label, maxLength, allowEmpty = false) => {
  if (value === null || value === undefined) return null
  if (typeof value !== 'string') throw createError(`${label} is invalid.`, 422)
  const trimmed = value.trim()
  if (!trimmed && !allowEmpty) throw createError(`${label} is invalid.`, 422)
  if (trimmed.length > maxLength) throw createError(`${label} is invalid.`, 422)
  return trimmed
}

const parseDate = (value, label) => {
  if (value === null || value === undefined || value === '') return null
  if (typeof value !== 'string' || Number.isNaN(new Date(value).getTime())) throw createError(`${label} is invalid.`, 422)
  return value
}

const validateVoiceCommand = (input) => {
  if (!input || typeof input !== 'object' || Array.isArray(input)) throw createError('Voice command must be a JSON object.', 422)
  if (!actions.includes(input.action)) throw createError('Unsupported voice action.', 422)
  if (!targets.includes(input.target)) throw createError('Unsupported voice target.', 422)
  if (!actionTargets[input.action].includes(input.target)) throw createError('Voice action and target do not match.', 422)
  if (input.priority !== null && input.priority !== undefined && !priorities.includes(input.priority)) throw createError('Voice command priority is invalid.', 422)
  if (input.status !== null && input.status !== undefined && !statuses.includes(input.status)) throw createError('Voice command status is invalid.', 422)
  if (input.targetItemId !== null && input.targetItemId !== undefined) {
    if (typeof input.targetItemId !== 'string' || !objectIdPattern.test(input.targetItemId.trim())) throw createError('Voice command target ID is invalid.', 422)
  }
  if (typeof input.needsClarification !== 'boolean') throw createError('Voice command clarification flag is invalid.', 422)
  if (input.clarificationQuestion !== null && input.clarificationQuestion !== undefined && typeof input.clarificationQuestion !== 'string') throw createError('Voice clarification is invalid.', 422)

  const taskAction = taskActions.has(input.action)
  const titleLimit = taskAction || input.action === 'rename_todo_list' ? 160 : 200
  const title = optionalString(input.title, 'Voice command title', titleLimit)
  const listName = optionalString(input.listName, 'Voice command list name', 100)
  const newTitle = optionalString(input.newTitle, 'Voice command new title', input.action === 'rename_todo_list' ? 100 : titleLimit)
  const description = input.description === null || input.description === undefined ? null : optionalString(input.description, 'Voice command description', 2000, true)
  const dueDateTime = parseDate(input.dueDateTime, 'Voice command date')
  const dateFrom = parseDate(input.dateFrom, 'Voice command start date')
  const dateTo = parseDate(input.dateTo, 'Voice command end date')
  if (dateFrom && dateTo && new Date(dateFrom).getTime() > new Date(dateTo).getTime()) throw createError('Voice command date range is invalid.', 422)
  const targetItemId = input.targetItemId ? input.targetItemId.trim() : null

  if (!input.needsClarification) {
    if (['create_task', 'update_task', 'complete_task', 'delete_task', 'get_task'].includes(input.action) && !title && !targetItemId) throw createError('A task title or target ID is required.', 422)
    if (input.action === 'create_task' && !title) throw createError('A task title is required.', 422)
    if (input.action === 'update_task' && !newTitle && !description && !dueDateTime && !input.priority && !input.status) throw createError('Provide at least one task field to update.', 422)
    if (input.action === 'create_todo_list' && !listName) throw createError('A To-Do list name is required.', 422)
    if (['delete_todo_list', 'list_todo_items'].includes(input.action) && !listName) throw createError('A To-Do list name is required.', 422)
    if (input.action === 'rename_todo_list' && (!listName || (!newTitle && !title))) throw createError('A To-Do list name and a new name are required.', 422)
    if (input.action === 'add_todo_item' && (!title || !listName)) throw createError('An item title and list name are required.', 422)
    if (['update_todo_item', 'complete_todo_item', 'delete_todo_item'].includes(input.action) && !listName) throw createError('A To-Do list name is required.', 422)
    if (['update_todo_item', 'complete_todo_item', 'delete_todo_item'].includes(input.action) && !title && !targetItemId) throw createError('An item title or target ID is required.', 422)
    if (input.action === 'update_todo_item' && !newTitle) throw createError('A new item title is required.', 422)
  }

  return {
    action: input.action,
    target: input.target,
    title,
    newTitle,
    description,
    dueDateTime,
    priority: input.priority ?? null,
    status: input.status ?? null,
    targetItemId,
    listName,
    dateFrom,
    dateTo,
    needsClarification: input.needsClarification,
    clarificationQuestion: input.clarificationQuestion || null,
  }
}

module.exports = { actions, targets, validateVoiceCommand }
