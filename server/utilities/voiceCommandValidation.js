const { createError } = require('./response')
const { priorities, statuses } = require('./taskValidation')

const actions = ['create_task', 'list_tasks', 'update_task', 'complete_task', 'delete_task', 'create_todo_list', 'rename_todo_list', 'delete_todo_list', 'add_todo_item', 'update_todo_item', 'complete_todo_item', 'delete_todo_item', 'list_todo_items']
const targets = ['task', 'todo_list', 'todo_item', 'tasks', 'todo_items']
const actionTargets = { create_task: ['task'], list_tasks: ['tasks'], update_task: ['task'], complete_task: ['task'], delete_task: ['task'], create_todo_list: ['todo_list'], rename_todo_list: ['todo_list'], delete_todo_list: ['todo_list'], add_todo_item: ['todo_item'], update_todo_item: ['todo_item'], complete_todo_item: ['todo_item'], delete_todo_item: ['todo_item'], list_todo_items: ['todo_items'] }

const validateVoiceCommand = (input) => {
  if (!input || typeof input !== 'object') throw createError('Voice command must be a JSON object.', 422)
  if (!actions.includes(input.action)) throw createError('Unsupported voice action.', 422)
  if (!targets.includes(input.target)) throw createError('Unsupported voice target.', 422)
  if (!actionTargets[input.action].includes(input.target)) throw createError('Voice action and target do not match.', 422)
  if (input.title !== null && input.title !== undefined && (typeof input.title !== 'string' || input.title.trim().length > 200)) throw createError('Voice command title is invalid.', 422)
  if (input.description !== null && input.description !== undefined && typeof input.description !== 'string') throw createError('Voice command description is invalid.', 422)
  if (input.priority !== null && input.priority !== undefined && !priorities.includes(input.priority)) throw createError('Voice command priority is invalid.', 422)
  if (input.status !== null && input.status !== undefined && !statuses.includes(input.status)) throw createError('Voice command status is invalid.', 422)
  if (input.dueDateTime !== null && input.dueDateTime !== undefined && (typeof input.dueDateTime !== 'string' || Number.isNaN(new Date(input.dueDateTime).getTime()))) throw createError('Voice command date is invalid.', 422)
  if (input.targetItemId !== null && input.targetItemId !== undefined && typeof input.targetItemId !== 'string') throw createError('Voice command target ID is invalid.', 422)
  if (input.listName !== null && input.listName !== undefined && (typeof input.listName !== 'string' || input.listName.trim().length > 100)) throw createError('Voice command list name is invalid.', 422)
  if (typeof input.needsClarification !== 'boolean') throw createError('Voice command clarification flag is invalid.', 422)
  if (input.clarificationQuestion !== null && input.clarificationQuestion !== undefined && typeof input.clarificationQuestion !== 'string') throw createError('Voice clarification is invalid.', 422)
  if (!input.needsClarification) {
    if (['create_task', 'update_task', 'complete_task', 'delete_task'].includes(input.action) && !input.title && !input.targetItemId) throw createError('A task title or target ID is required.', 422)
    if (input.action === 'create_todo_list' && !input.listName) throw createError('A To-Do list name is required.', 422)
    if (['rename_todo_list', 'delete_todo_list', 'list_todo_items'].includes(input.action) && !input.listName) throw createError('A To-Do list name is required.', 422)
    if (['add_todo_item', 'update_todo_item', 'complete_todo_item', 'delete_todo_item'].includes(input.action) && (!input.title || !input.listName)) throw createError('An item title and list name are required.', 422)
  }
  return { action: input.action, target: input.target, title: input.title?.trim() || null, description: input.description || null, dueDateTime: input.dueDateTime || null, priority: input.priority || 'Medium', status: input.status || 'Pending', targetItemId: input.targetItemId || null, listName: input.listName?.trim() || null, needsClarification: input.needsClarification, clarificationQuestion: input.clarificationQuestion || null }
}

module.exports = { actions, targets, validateVoiceCommand }