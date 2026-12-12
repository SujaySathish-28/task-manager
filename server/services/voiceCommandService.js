const mongoose = require('mongoose')
const Task = require('../models/Task')
const TodoList = require('../models/TodoList')
const TodoItem = require('../models/TodoItem')
const VoiceCommand = require('../models/VoiceCommand')
const { aiApiKey, aiApiUrl, aiModel, aiProvider } = require('../config/env')
const { createError } = require('../utilities/response')
const { parseDateFilter } = require('../utilities/taskValidation')
const { validateVoiceCommand } = require('../utilities/voiceCommandValidation')

const escapeRegex = (value) => String(value ?? '').replace(/[.*+?^${}()|[\]\\]/g, '\\$&')
const publicDoc = (value) => value?.toObject ? value.toObject() : value
const localParts = (date, timeZone) => Object.fromEntries(new Intl.DateTimeFormat('en-CA', { timeZone, year: 'numeric', month: '2-digit', day: '2-digit' }).formatToParts(date).filter(({ type }) => type !== 'literal').map(({ type, value }) => [type, Number(value)]))
const zonedDate = (year, month, day, hour, minute, timeZone) => {
  const guess = Date.UTC(year, month - 1, day, hour, minute)
  const parts = Object.fromEntries(new Intl.DateTimeFormat('en-US', { timeZone, year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hour12: false }).formatToParts(new Date(guess)).filter(({ type }) => type !== 'literal').map(({ type, value }) => [type, Number(value)]))
  const represented = Date.UTC(parts.year, parts.month - 1, parts.day, parts.hour === 24 ? 0 : parts.hour, parts.minute)
  return new Date(guess - (represented - guess))
}
const titleWithoutSchedule = (value) => value.replace(/\b(?:today|tomorrow|next\s+(?:monday|tuesday|wednesday|thursday|friday|saturday|sunday))\b/gi, '').replace(/\bat\s+\d{1,2}(?::\d{2})?\s*(?:am|pm)\b/gi, '').replace(/\s+/g, ' ').trim()

const parseDateTime = (text, timeZone) => {
  const dateMatch = text.match(/\b(today|tomorrow|next\s+(?:monday|tuesday|wednesday|thursday|friday|saturday|sunday))\b/i)
  const timeMatch = text.match(/\bat\s+(\d{1,2})(?::(\d{2}))?\s*(am|pm)\b/i)
  if (!dateMatch && !timeMatch) return null
  if (!timeZone) return { needsClarification: true, clarificationQuestion: 'What timezone should I use for that date and time?' }
  if (!timeMatch) return { needsClarification: true, clarificationQuestion: 'What time should I use for that date?' }
  const timeZoneValue = timeZone
  let base = localParts(new Date(), timeZoneValue)
  const datePhrase = dateMatch?.[1].toLowerCase()
  if (datePhrase === 'tomorrow') { const next = new Date(Date.UTC(base.year, base.month - 1, base.day + 1)); base = localParts(next, 'UTC') }
  if (datePhrase?.startsWith('next ')) {
    const wanted = ['sunday', 'monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday'].indexOf(datePhrase.slice(5))
    const current = new Date(Date.UTC(base.year, base.month - 1, base.day)).getUTCDay()
    const days = ((wanted - current + 7) % 7) || 7
    const next = new Date(Date.UTC(base.year, base.month - 1, base.day + days)); base = localParts(next, 'UTC')
  }
  let hour = Number(timeMatch[1]); const minute = Number(timeMatch[2] || 0); const meridiem = timeMatch[3].toLowerCase()
  if (hour < 1 || hour > 12 || minute > 59) return { needsClarification: true, clarificationQuestion: 'What valid time should I use?' }
  if (meridiem === 'pm' && hour !== 12) hour += 12
  if (meridiem === 'am' && hour === 12) hour = 0
  return { value: zonedDate(base.year, base.month, base.day, hour, minute, timeZoneValue).toISOString() }
}

const ruleParse = (transcript, timeZone) => {
  const text = transcript.trim().replace(/[.!?]+$/, '')
  let match = text.match(/^(?:create|add) (?:a )?task(?: named| called| titled)? (.+)$/i)
  if (match) { const date = parseDateTime(match[1], timeZone); return validateVoiceCommand({ action: 'create_task', target: 'task', title: titleWithoutSchedule(match[1]), dueDateTime: date?.value || null, priority: 'Medium', status: 'Pending', needsClarification: Boolean(date?.needsClarification), clarificationQuestion: date?.clarificationQuestion || null }) }
  match = text.match(/^(?:show|list) (?:my )?(pending|in progress|completed)? ?tasks$/i)
  if (match) { const status = match[1] ? match[1].replace(/\bin progress\b/i, 'In Progress').replace(/^pending$/i, 'Pending').replace(/^completed$/i, 'Completed') : null; return validateVoiceCommand({ action: 'list_tasks', target: 'tasks', status, needsClarification: false, clarificationQuestion: null }) }
  match = text.match(/^mark (.+?) as completed$/i)
  if (match) return validateVoiceCommand({ action: 'complete_task', target: 'task', title: match[1].trim(), needsClarification: false, clarificationQuestion: null })
  match = text.match(/^delete (?:the )?task(?: named| called| titled)? (.+)$/i)
  if (match) return validateVoiceCommand({ action: 'delete_task', target: 'task', title: match[1].trim(), needsClarification: false, clarificationQuestion: null })
  match = text.match(/^(?:change|reschedule) (?:my )?(.+?) task to (.+)$/i)
  if (match) { const date = parseDateTime(match[2], timeZone); return validateVoiceCommand({ action: 'update_task', target: 'task', title: match[1].trim(), dueDateTime: date?.value || null, needsClarification: Boolean(date?.needsClarification), clarificationQuestion: date?.clarificationQuestion || null }) }
  match = text.match(/^(?:create|add) (?:a )?(?:to-do )?list(?: named| called| titled)? (.+)$/i)
  if (match) return validateVoiceCommand({ action: 'create_todo_list', target: 'todo_list', listName: match[1].trim(), needsClarification: false, clarificationQuestion: null })
  match = text.match(/^add (.+?) to my (.+?) list$/i)
  if (match) return validateVoiceCommand({ action: 'add_todo_item', target: 'todo_item', title: match[1].trim(), listName: match[2].trim(), needsClarification: false, clarificationQuestion: null })
  match = text.match(/^mark (.+?) as completed in my (.+?) list$/i)
  if (match) return validateVoiceCommand({ action: 'complete_todo_item', target: 'todo_item', title: match[1].trim(), listName: match[2].trim(), needsClarification: false, clarificationQuestion: null })
  match = text.match(/^(?:show|list) (?:my )?(?:items in )?(?:the )?(.+?) list$/i)
  if (match) return validateVoiceCommand({ action: 'list_todo_items', target: 'todo_items', listName: match[1].trim(), needsClarification: false, clarificationQuestion: null })
  return validateVoiceCommand({ action: 'list_tasks', target: 'tasks', needsClarification: true, clarificationQuestion: 'I could not identify a supported command. Try “Create a task named Study.”' })
}

const providerParse = async (transcript, timeZone) => {
  if (!aiProvider || !aiApiKey || !aiApiUrl || !aiModel) return ruleParse(transcript, timeZone)
  const controller = new AbortController(); const timer = setTimeout(() => controller.abort(), 10000)
  try {
    const response = await fetch(aiApiUrl, { method: 'POST', signal: controller.signal, headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${aiApiKey}` }, body: JSON.stringify({ model: aiModel, temperature: 0, response_format: { type: 'json_object' }, messages: [{ role: 'system', content: 'Return only JSON matching the supported voice command schema. Allowed actions: create_task, list_tasks, update_task, complete_task, delete_task, create_todo_list, rename_todo_list, delete_todo_list, add_todo_item, update_todo_item, complete_todo_item, delete_todo_item, list_todo_items. Never include database queries. User timezone: ' + (timeZone || 'UTC') }, { role: 'user', content: transcript }] }) })
    if (!response.ok) throw createError('The AI command provider returned an error.', 502)
    const payload = await response.json(); const content = payload.choices?.[0]?.message?.content
    if (!content) throw createError('The AI command provider returned no command.', 502)
    return validateVoiceCommand(JSON.parse(content.replace(/^```json\s*|\s*```$/g, '')))
  } catch (error) {
    if (error.name === 'AbortError') throw createError('The AI command provider timed out.', 504)
    throw error.statusCode ? error : createError('The AI command provider returned invalid command data.', 502)
  } finally { clearTimeout(timer) }
}

const findOneOrClarify = async (model, query, label) => {
  const matches = await model.find(query).limit(3)
  if (!matches.length) throw createError(`${label} was not found.`, 404)
  if (matches.length > 1) return { clarification: { question: `I found multiple matching ${label.toLowerCase()}s. Please be more specific.`, matches: matches.map((item) => ({ id: item._id, title: item.title || item.name })) } }
  return { value: matches[0] }
}

const executeCommand = async (command, userId, confirmed = false, timeZone) => {
  const userQuery = { userId }
  if (command.action.startsWith('delete_') && !confirmed) return { requiresConfirmation: true, message: 'This deletion requires explicit confirmation.', command }
  if (command.action === 'create_task') {
    const task = await Task.create({ userId, title: command.title, description: command.description ?? '', dueDateTime: command.dueDateTime, ...(command.priority && { priority: command.priority }), ...(command.status && { status: command.status }) })
    return { message: 'Your task has been created.', data: { task: publicDoc(task) } }
  }
  if (command.action === 'list_tasks') {
    const dueFilter = {}
    const from = parseDateFilter(command.dateFrom, 'dateFrom', timeZone)
    const to = parseDateFilter(command.dateTo, 'dateTo', timeZone)
    if (from || to) dueFilter.dueDateTime = { ...(from && { $gte: from }), ...(to && { $lte: to }) }
    const query = { ...userQuery, ...(command.status ? { status: command.status } : {}), ...dueFilter }
    const [tasks, total] = await Promise.all([
      Task.find(query).sort({ dueDateTime: 1, createdAt: -1 }).limit(20),
      Task.countDocuments(query),
    ])
    return { message: `I found ${total} task${total === 1 ? '' : 's'}.`, data: { tasks: tasks.map(publicDoc), total } }
  }
  if (['update_task', 'complete_task', 'delete_task', 'get_task'].includes(command.action)) {
    const found = command.targetItemId && mongoose.isValidObjectId(command.targetItemId) ? { value: await Task.findOne({ ...userQuery, _id: command.targetItemId }) } : await findOneOrClarify(Task, { ...userQuery, title: new RegExp(`^${escapeRegex(command.title)}$`, 'i') }, 'Task')
    if (found.clarification) return found
    if (!found.value) throw createError('Task was not found.', 404)
    if (command.action === 'get_task') {
      const task = publicDoc(found.value)
      return { message: `Your ${task.title} task is ${task.status === 'Completed' ? 'completed' : `not completed (${task.status})`}.`, data: { task } }
    }
    if (command.action === 'delete_task') {
      await Task.deleteOne({ _id: found.value._id, userId })
      return { message: 'Your task has been deleted.', data: { task: publicDoc(found.value) } }
    }
    const fields = command.action === 'complete_task' ? { status: 'Completed' } : { ...(command.newTitle && { title: command.newTitle }), ...(command.description !== null && command.description !== undefined && { description: command.description }), ...(command.dueDateTime !== null && command.dueDateTime !== undefined && { dueDateTime: new Date(command.dueDateTime) }), ...(command.priority && { priority: command.priority }), ...(command.status && { status: command.status }) }
    const task = await Task.findOneAndUpdate({ _id: found.value._id, userId }, fields, { returnDocument: 'after', runValidators: true })
    return { message: command.action === 'complete_task' ? 'Your task has been completed.' : 'Your task has been updated.', data: { task: publicDoc(task) } }
  }
  if (command.action === 'create_todo_list') {
    const list = await TodoList.create({ userId, name: command.listName })
    return { message: 'Your To-Do list has been created.', data: { list: publicDoc(list) } }
  }
  if (command.action === 'list_todo_lists') {
    const lists = await TodoList.find(userQuery).sort({ createdAt: -1 })
    const itemCounts = await TodoItem.aggregate([
      { $match: { userId, listId: { $in: lists.map((list) => list._id) } } },
      { $group: { _id: '$listId', total: { $sum: 1 }, completed: { $sum: { $cond: ['$isCompleted', 1, 0] } } } },
    ])
    const countsByList = new Map(itemCounts.map((counts) => [String(counts._id), counts]))
    const withProgress = lists.map((list) => {
      const counts = countsByList.get(String(list._id))
      return { ...publicDoc(list), progress: counts ? { total: counts.total, completed: counts.completed } : { total: 0, completed: 0 } }
    })
    return { message: withProgress.length ? `You have ${withProgress.length} To-Do list${withProgress.length === 1 ? '' : 's'}.` : 'You have no To-Do lists yet.', data: { lists: withProgress } }
  }
  const listResult = await findOneOrClarify(TodoList, { ...userQuery, name: new RegExp(`^${escapeRegex(command.listName)}$`, 'i') }, 'To-Do list')
  if (listResult.clarification) return listResult
  const list = listResult.value
  if (command.action === 'delete_todo_list') {
    await TodoItem.deleteMany({ userId, listId: list._id })
    await TodoList.deleteOne({ userId, _id: list._id })
    return { message: 'Your To-Do list has been deleted.', data: { list: publicDoc(list) } }
  }
  if (command.action === 'list_todo_items') {
    const items = await TodoItem.find({ ...userQuery, listId: list._id }).sort({ createdAt: 1 })
    return { message: `I found ${items.length} item${items.length === 1 ? '' : 's'} in ${list.name}.`, data: { list: publicDoc(list), items: items.map(publicDoc) } }
  }
  if (command.action === 'rename_todo_list') {
    const renamed = await TodoList.findOneAndUpdate({ _id: list._id, userId }, { name: command.newTitle || command.title }, { returnDocument: 'after', runValidators: true })
    return { message: 'Your To-Do list has been renamed.', data: { list: publicDoc(renamed) } }
  }
  if (command.action === 'add_todo_item') {
    const item = await TodoItem.create({ userId, listId: list._id, title: command.title, isCompleted: false })
    return { message: 'Your To-Do item has been added.', data: { item: publicDoc(item) } }
  }
  const itemResult = command.targetItemId && mongoose.isValidObjectId(command.targetItemId) ? { value: await TodoItem.findOne({ ...userQuery, listId: list._id, _id: command.targetItemId }) } : await findOneOrClarify(TodoItem, { ...userQuery, listId: list._id, title: new RegExp(`^${escapeRegex(command.title)}$`, 'i') }, 'To-Do item')
  if (itemResult.clarification) return itemResult
  if (!itemResult.value) throw createError('To-Do item was not found.', 404)
  if (command.action === 'delete_todo_item') {
    await TodoItem.deleteOne({ _id: itemResult.value._id, userId, listId: list._id })
    return { message: 'Your To-Do item has been deleted.', data: { item: publicDoc(itemResult.value) } }
  }
  const item = await TodoItem.findOneAndUpdate({ _id: itemResult.value._id, userId, listId: list._id }, command.action === 'complete_todo_item' ? { isCompleted: true } : { title: command.newTitle }, { returnDocument: 'after', runValidators: true })
  return { message: command.action === 'complete_todo_item' ? 'Your To-Do item has been completed.' : 'Your To-Do item has been updated.', data: { item: publicDoc(item) } }
}

const interpretTranscript = (transcript, timeZone) => providerParse(transcript, timeZone)

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))

const waitForCommandResult = async (userId, commandId, timeoutMs = 15000) => {
  const deadline = Date.now() + timeoutMs
  while (Date.now() < deadline) {
    const existing = await VoiceCommand.findOne({ userId, commandId })
    if (!existing) return null
    if (existing.status === 'completed' || existing.result) return existing.result
    if (existing.status === 'failed') return null
    await sleep(50)
  }
  throw createError('This command is still being processed. Try again shortly.', 409)
}

const executeOnce = async (command, userId, confirmed, commandId, timeZone) => {
  if (!commandId) return executeCommand(command, userId, confirmed, timeZone)

  let reservation
  try {
    reservation = await VoiceCommand.create({ userId, commandId, action: command.action, status: 'processing' })
  } catch (error) {
    if (error.code !== 11000) throw error
    let existingResult = null
    try {
      existingResult = await waitForCommandResult(userId, commandId)
    } catch (waitError) {
      if (waitError.statusCode !== 409) throw waitError
    }
    if (existingResult) return existingResult
    const staleBefore = new Date(Date.now() - 60 * 1000)
    reservation = await VoiceCommand.findOneAndUpdate(
      { userId, commandId, $or: [{ status: 'failed' }, { status: 'processing', updatedAt: { $lt: staleBefore } }] },
      { $set: { action: command.action, status: 'processing', result: null, error: null } },
      { new: true },
    )
    if (!reservation) throw createError('This command is still being processed. Try again shortly.', 409)
  }

  try {
    const result = await executeCommand(command, userId, confirmed, timeZone)
    if (result.requiresConfirmation || result.clarification) {
      await VoiceCommand.deleteOne({ _id: reservation._id })
      return result
    }
    reservation.status = 'completed'
    reservation.result = result
    await reservation.save()
    return result
  } catch (error) {
    await VoiceCommand.updateOne({ _id: reservation._id }, { $set: { status: 'failed', error: String(error.message || 'Command failed.').slice(0, 500) } })
    throw error
  }
}

module.exports = { executeOnce, interpretTranscript, ruleParse }
