const test = require('node:test')
const assert = require('node:assert/strict')
const { validateTaskFields } = require('../utilities/taskValidation')
const { validateVoiceCommand } = require('../utilities/voiceCommandValidation')
const { ruleParse } = require('../services/voiceCommandService')

test('task validation rejects invalid priority and accepts an undated task', () => {
  assert.throws(() => validateTaskFields({ title: 'Study', priority: 'Urgent' }), /Priority/)
  assert.deepEqual(validateTaskFields({ title: 'Study' }), { title: 'Study' })
})

test('voice parser extracts a task date and time with timezone', () => {
  const command = ruleParse('Create a task named Study DBMS tomorrow at 8 PM', 'UTC')
  assert.equal(command.action, 'create_task')
  assert.equal(command.title, 'Study DBMS')
  assert.match(command.dueDateTime, /^20\d\d-\d\d-\d\dT20:00:00\.000Z$/)
})

test('voice parser requests timezone instead of guessing', () => {
  const command = ruleParse('Create a task named Study tomorrow at 8 PM')
  assert.equal(command.needsClarification, true)
  assert.match(command.clarificationQuestion, /timezone/i)
})

test('structured voice validation rejects unsupported actions and mismatched targets', () => {
  assert.throws(() => validateVoiceCommand({ action: 'drop_database', target: 'task', needsClarification: false }), /Unsupported voice action/)
  assert.throws(() => validateVoiceCommand({ action: 'create_task', target: 'todo_list', title: 'Study', needsClarification: false }), /do not match/)
})
