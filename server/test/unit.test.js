const test = require('node:test')
const assert = require('node:assert/strict')
const { escapeRegex, validateDateRange, validateTaskFields } = require('../utilities/taskValidation')
const { validateVoiceCommand } = require('../utilities/voiceCommandValidation')
const { ruleParse } = require('../services/voiceCommandService')
const {
  normalizeEmail,
  validateAccountDeletion,
  validateEmailUpdate,
  validatePasswordUpdate,
  validateProfileUpdate,
  validateSignup,
} = require('../utilities/validation')
const { localDayRange } = require('../utilities/timezone')
const {
  defaultAssistantProfile,
  supportedWakeWords,
  validateAssistantProfileUpdate,
} = require('../utilities/assistantValidation')

test('task validation rejects invalid priority and accepts an undated task', () => {
  assert.throws(() => validateTaskFields({ title: 'Study', priority: 'Urgent' }), /Priority/)
  assert.deepEqual(validateTaskFields({ title: 'Study' }), { title: 'Study' })
  assert.throws(() => validateTaskFields({ title: 'Study', description: 'x'.repeat(2001) }), /2000 characters/)
  assert.throws(() => validateTaskFields({ title: 42 }), /Title must be a string/)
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

test('voice parser resolves a reschedule to the stated day', () => {
  const command = ruleParse('Reschedule my Study task to tomorrow at 8 PM', 'UTC')
  assert.equal(command.action, 'update_task')
  assert.equal(command.title, 'Study')
  assert.match(command.dueDateTime, /^20\d\d-\d\d-\d\dT20:00:00\.000Z$/)
  assert.equal(command.priority, null)
  assert.equal(command.status, null)
})

test('voice validation keeps omitted update fields unset and enforces model limits', () => {
  const update = validateVoiceCommand({ action: 'update_task', target: 'task', title: 'Study', description: 'Updated notes', needsClarification: false })
  assert.equal(update.priority, null)
  assert.equal(update.status, null)
  assert.throws(() => validateVoiceCommand({ action: 'create_task', target: 'task', title: 'x'.repeat(161), needsClarification: false }), /title is invalid/)
  assert.throws(() => validateVoiceCommand({ action: 'create_task', target: 'task', title: 'Study', description: 'x'.repeat(2001), needsClarification: false }), /description is invalid/)
})

test('structured voice validation rejects unsupported actions and mismatched targets', () => {
  assert.throws(() => validateVoiceCommand({ action: 'drop_database', target: 'task', needsClarification: false }), /Unsupported voice action./)
  assert.throws(() => validateVoiceCommand({ action: 'create_task', target: 'tasks', title: 'Study', needsClarification: false }), /do not match/)
})

test('voice validation accepts get_task and a listing date range', () => {
  const status = validateVoiceCommand({ action: 'get_task', target: 'task', title: 'Study', needsClarification: false })
  assert.equal(status.action, 'get_task')
  assert.equal(status.title, 'Study')
  const range = validateVoiceCommand({ action: 'list_tasks', target: 'tasks', needsClarification: false, dateFrom: '2026-10-14T00:00:00+05:30', dateTo: '2026-10-14T23:59:59+05:30' })
  assert.equal(range.dateFrom, '2026-10-14T00:00:00+05:30')
  assert.equal(range.dateTo, '2026-10-14T23:59:59+05:30')
})

test('voice validation rejects a malformed or reversed date range', () => {
  assert.throws(() => validateVoiceCommand({ action: 'list_tasks', target: 'tasks', needsClarification: false, dateFrom: 'not-a-date' }), /start date is invalid/)
  assert.throws(() => validateVoiceCommand({ action: 'list_tasks', target: 'tasks', needsClarification: false, dateFrom: '2026-10-15T00:00:00Z', dateTo: '2026-10-14T00:00:00Z' }), /date range is invalid/)
})

test('get_task without a title is rejected', () => {
  assert.throws(() => validateVoiceCommand({ action: 'get_task', target: 'task', needsClarification: false }), /title or target ID/)
})

test('signup validation enforces string fields, name bounds, and bcrypt limits', () => {
  assert.equal(validateSignup({ name: 'Ada Lovelace', email: 'ada@example.com', password: 'StrongPass123', confirmPassword: 'StrongPass123' }), null)
  assert.match(validateSignup({ name: 'A', email: 'ada@example.com', password: 'StrongPass123', confirmPassword: 'StrongPass123' }), /at least 2/)
  assert.match(validateSignup({ name: 'x'.repeat(81), email: 'ada@example.com', password: 'StrongPass123', confirmPassword: 'StrongPass123' }), /80 characters/)
  assert.match(validateSignup({ name: {}, email: 'ada@example.com', password: 'StrongPass123', confirmPassword: 'StrongPass123' }), /must be a string/)
  assert.match(validateSignup({ name: 'Ada', email: 'ada@example.com', password: 'x'.repeat(73), confirmPassword: 'x'.repeat(73) }), /72 bytes/)
})

test('local day ranges respect the requested timezone', () => {
  const kolkata = localDayRange('Asia/Kolkata', new Date('2026-10-23T20:00:00.000Z'))
  assert.equal(kolkata.start.toISOString(), '2026-10-23T18:30:00.000Z')
  assert.equal(kolkata.end.toISOString(), '2026-10-24T18:30:00.000Z')
  const fallback = localDayRange('not/a-timezone', new Date('2026-10-23T20:00:00.000Z'))
  assert.equal(fallback.timeZone, 'UTC')
  assert.equal(fallback.start.toISOString(), '2026-10-23T00:00:00.000Z')
})

test('profile validation enforces the name length bounds', () => {
  assert.equal(validateProfileUpdate({ name: '  Ada Lovelace  ' }), null)
  assert.match(validateProfileUpdate({ name: 'A' }), /at least 2/)
  assert.match(validateProfileUpdate({ name: '   ' }), /at least 2/)
  assert.match(validateProfileUpdate({ name: 'x'.repeat(81) }), /80 characters or fewer/)
})

test('email update requires a well formed address and the current password', () => {
  assert.equal(validateEmailUpdate({ email: 'new@example.com', password: 'StrongPass123' }), null)
  assert.match(validateEmailUpdate({ email: 'bad-email', password: 'StrongPass123' }), /valid email/)
  assert.match(validateEmailUpdate({ email: 'new@example.com' }), /current password is required/)
})

test('password update requires a strong, different, confirmed password', () => {
  assert.equal(validatePasswordUpdate({ currentPassword: 'OldPass123', newPassword: 'NewPass123', confirmPassword: 'NewPass123' }), null)
  assert.match(validatePasswordUpdate({ newPassword: 'NewPass123', confirmPassword: 'NewPass123' }), /current password is required/)
  assert.match(validatePasswordUpdate({ currentPassword: 'OldPass123', newPassword: 'short', confirmPassword: 'short' }), /at least 8/)
  assert.match(validatePasswordUpdate({ currentPassword: 'SamePass123', newPassword: 'SamePass123', confirmPassword: 'SamePass123' }), /different/)
  assert.match(validatePasswordUpdate({ currentPassword: 'OldPass123', newPassword: 'NewPass123', confirmPassword: 'OtherPass123' }), /do not match/)
})

test('account deletion requires the password and an exact DELETE confirmation', () => {
  assert.equal(validateAccountDeletion({ password: 'StrongPass123', confirm: 'DELETE' }), null)
  assert.match(validateAccountDeletion({ confirm: 'DELETE' }), /current password is required/)
  assert.match(validateAccountDeletion({ password: 'StrongPass123', confirm: 'delete' }), /Type DELETE/)
  assert.match(validateAccountDeletion({ password: 'StrongPass123' }), /Type DELETE/)
})

test('email normalisation trims and lowercases the address', () => {
  assert.equal(normalizeEmail('  Ada@Example.COM '), 'ada@example.com')
})

test('task search escaping neutralises regex metacharacters', () => {
  assert.equal(escapeRegex('a.b*c+d?'), 'a\\.b\\*c\\+d\\?')
  assert.equal(new RegExp(`^${escapeRegex('Study (DBMS)')}$`, 'i').test('Study (DBMS)'), true)
  assert.equal(new RegExp(`^${escapeRegex('Study (DBMS)')}$`, 'i').test('Study DBMS'), false)
})

test('assistant profile validation enforces its schema', () => {
  assert.deepEqual(validateAssistantProfileUpdate({
    displayName: '  Nova  ',
    wakeWordProfile: 'nova',
    voiceEnabled: false,
    onboardingCompleted: true,
  }), { displayName: 'Nova', wakeWordProfile: 'nova', voiceEnabled: false, onboardingCompleted: true })

  assert.deepEqual(validateAssistantProfileUpdate({ notificationPreferences: { alarms: false } }), { notificationPreferences: { alarms: false } })
  assert.throws(() => validateAssistantProfileUpdate({}), /at least one/)
  assert.throws(() => validateAssistantProfileUpdate(null), /must be an object/)
  assert.throws(() => validateAssistantProfileUpdate({ displayName: 'A' }), /at least 2/)
  assert.throws(() => validateAssistantProfileUpdate({ displayName: 'x'.repeat(41) }), /40 characters/)
  assert.throws(() => validateAssistantProfileUpdate({ displayName: 42 }), /must be a string/)
  assert.throws(() => validateAssistantProfileUpdate({ wakeWordProfile: 'unknown' }), /Wake-word profile/)
  assert.throws(() => validateAssistantProfileUpdate({ voiceEnabled: 'yes' }), /true or false/)
  assert.throws(() => validateAssistantProfileUpdate({ voiceLanguage: 'not a tag!' }), /valid language tag/)
  assert.throws(() => validateAssistantProfileUpdate({ notificationPreferences: { alarms: 'no' } }), /true or false/)
  assert.throws(() => validateAssistantProfileUpdate({ notificationPreferences: { unsupported: true } }), /Unsupported notification/)
  assert.throws(() => validateAssistantProfileUpdate({ unknownField: true }), /Unsupported assistant profile field/)
  assert.deepEqual(supportedWakeWords, ['magnus', 'jarvis', 'nova', 'friday', 'athena'])
})

test('assistant defaults return a fresh notification preferences object', () => {
  const first = defaultAssistantProfile()
  const second = defaultAssistantProfile()
  first.notificationPreferences.alarms = false
  assert.equal(second.notificationPreferences.alarms, true)
})

test('task date range rejects a reversed window', () => {
  assert.equal(validateDateRange(new Date('2026-10-10'), new Date('2026-10-12')), undefined)
  assert.equal(validateDateRange(new Date('2026-10-10'), new Date('2026-10-10')), undefined)
  assert.equal(validateDateRange(null, new Date('2026-10-10')), undefined)
  assert.throws(() => validateDateRange(new Date('2026-10-12'), new Date('2026-10-10')), /on or before/)
})
