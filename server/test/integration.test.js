process.env.NODE_ENV = 'test'
process.env.MONGODB_URI = process.env.TEST_MONGODB_URI || 'mongodb://127.0.0.1:27017/task-manager-test'
process.env.AUTH_SECRET = 'test-secret-that-is-long-enough-for-the-suite'

const test = require('node:test')
const assert = require('node:assert/strict')
const mongoose = require('mongoose')
const bcrypt = require('bcryptjs')
const request = require('supertest')
const app = require('../app')
const User = require('../models/User')
const Session = require('../models/Session')
const Task = require('../models/Task')
const TodoList = require('../models/TodoList')
const TodoItem = require('../models/TodoItem')
const VoiceCommand = require('../models/VoiceCommand')

const agent = () => request.agent(app)
const csrfToken = (response) => response.headers['set-cookie'].find((value) => value.startsWith('tm_csrf='))?.split(';')[0].split('=')[1]
const setupUser = async (client, suffix) => {
  const email = `test-${suffix}-${Date.now()}@example.com`
  const csrf = await client.get('/api/auth/csrf')
  const token = csrfToken(csrf)
  const signup = await client.post('/api/auth/signup').set('X-CSRF-Token', token).send({ name: `Test ${suffix}`, email, password: 'StrongPass123', confirmPassword: 'StrongPass123' })
  assert.equal(signup.status, 201)
  const login = await client.post('/api/auth/login').set('X-CSRF-Token', token).send({ email, password: 'StrongPass123' })
  assert.equal(login.status, 200)
  return { client, token: csrfToken(login) || token, userId: signup.body.data.user.id, email }
}

test('authenticated task, todo, voice, and ownership journey', async () => {
  await mongoose.connect(process.env.MONGODB_URI)
  const first = await setupUser(agent(), 'one')
  const second = await setupUser(agent(), 'two')
  const storedUser = await User.findById(first.userId).select('+passwordHash')
  assert.match(storedUser.passwordHash, /^\$2[aby]\$/)
  assert.equal(Object.prototype.hasOwnProperty.call((await first.client.get('/api/auth/me')).body.data.user, 'passwordHash'), false)
  assert.equal(await bcrypt.compare('StrongPass123', storedUser.passwordHash), true)

  assert.equal((await request(app).get('/api/tasks')).status, 401)
  assert.equal((await first.client.get('/api/dashboard')).status, 200)

  const createdTask = await first.client.post('/api/tasks').set('X-CSRF-Token', first.token).send({ title: 'Integration task', priority: 'High' })
  assert.equal(createdTask.status, 201)
  const taskId = createdTask.body.data.task._id
  assert.equal((await first.client.get(`/api/tasks/${taskId}`)).status, 200)
  assert.equal((await first.client.patch(`/api/tasks/${taskId}`).set('X-CSRF-Token', first.token).send({ status: 'Completed' })).body.data.task.status, 'Completed')
  assert.equal((await second.client.get(`/api/tasks/${taskId}`)).status, 404)
  assert.equal((await first.client.delete(`/api/tasks/${taskId}`).set('X-CSRF-Token', first.token)).status, 200)

  const createdList = await first.client.post('/api/todolists').set('X-CSRF-Token', first.token).send({ name: 'Shopping' })
  assert.equal(createdList.status, 201)
  const listId = createdList.body.data.list._id
  const createdItem = await first.client.post(`/api/todolists/${listId}/items`).set('X-CSRF-Token', first.token).send({ title: 'Milk' })
  assert.equal(createdItem.status, 201)
  const itemId = createdItem.body.data.item._id
  assert.equal((await second.client.get(`/api/todolists/${listId}`)).status, 404)
  assert.equal((await first.client.patch(`/api/todolists/${listId}/items/${itemId}`).set('X-CSRF-Token', first.token).send({ isCompleted: true })).body.data.item.isCompleted, true)
  assert.equal((await first.client.delete(`/api/todolists/${listId}`).set('X-CSRF-Token', first.token)).status, 200)
  assert.equal(await TodoItem.exists({ _id: itemId }), null)

  const voicePreview = await first.client.post('/api/voice/command').set('X-CSRF-Token', first.token).send({ transcript: 'Create a task named Voice task' })
  assert.equal(voicePreview.status, 200)
  assert.equal(voicePreview.body.data.requiresConfirmation, true)
  const voiceCreate = await first.client.post('/api/voice/command').set('X-CSRF-Token', first.token).send({ command: voicePreview.body.data.command, confirmed: true, commandId: `integration-${Date.now()}` })
  assert.equal(voiceCreate.status, 200)
  assert.equal(voiceCreate.body.data.result.data.task.title, 'Voice task')
  const invalidVoice = await first.client.post('/api/voice/command').set('X-CSRF-Token', first.token).send({ command: { action: 'drop_database', target: 'task', needsClarification: false }, confirmed: true })
  assert.equal(invalidVoice.status, 422)

  await Promise.all([User.deleteOne({ _id: first.userId }), User.deleteOne({ _id: second.userId })])
  await Promise.all([Session.deleteMany({ userId: { $in: [first.userId, second.userId] } }), Task.deleteMany({ userId: { $in: [first.userId, second.userId] } }), TodoList.deleteMany({ userId: { $in: [first.userId, second.userId] } }), TodoItem.deleteMany({ userId: { $in: [first.userId, second.userId] } }), VoiceCommand.deleteMany({ userId: { $in: [first.userId, second.userId] } })])
  await mongoose.disconnect()
})
