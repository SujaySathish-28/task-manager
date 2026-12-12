const assert = require('node:assert/strict')
const test = require('node:test')
const { validateReminderFields, validateReminderId } = require('../utilities/reminderValidation')

test('reminder validation requires title and remindAt', () => {
  assert.throws(() => validateReminderFields({ remindAt: '2026-06-10T10:00:00Z' }), /Title must be a string|Title is required/)
  assert.throws(() => validateReminderFields({ title: 'Call' }), /remindAt is required/)
})

test('reminder validation normalizes valid payload', () => {
  const fields = validateReminderFields({ title: '  Call dentist  ', notes: ' bring card ', remindAt: '2026-06-10T10:00:00Z', recurrence: { type: 'weekly', interval: 2 } })
  assert.equal(fields.title, 'Call dentist')
  assert.equal(fields.notes, 'bring card')
  assert.equal(fields.recurrence.type, 'weekly')
  assert.equal(fields.recurrence.interval, 2)
})

test('reminder validation rejects bad fields', () => {
  assert.throws(() => validateReminderFields({ title: 'x', remindAt: 'bad' }), /valid date/)
  assert.throws(() => validateReminderFields({ title: 'x', remindAt: '2026-06-10T10:00:00Z', recurrence: { type: 'yearly' } }), /none, daily, weekly, or monthly/)
  assert.throws(() => validateReminderFields({ title: 'x', remindAt: '2026-06-10T10:00:00Z', taskId: 'bad' }), /valid task ID/)
  assert.throws(() => validateReminderId('bad'), /Invalid reminder ID/)
})
