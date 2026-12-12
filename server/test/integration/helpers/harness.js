process.env.NODE_ENV = process.env.NODE_ENV || 'test'
process.env.MONGODB_URI = process.env.TEST_MONGODB_URI || 'mongodb://127.0.0.1:27017/task-manager-test'
process.env.AUTH_SECRET = process.env.AUTH_SECRET || 'test-secret-that-is-long-enough-for-the-suite'
process.env.AUTH_RATE_LIMIT = process.env.AUTH_RATE_LIMIT || '10000'
process.env.API_RATE_LIMIT = process.env.API_RATE_LIMIT || '10000'
process.env.VOICE_RATE_LIMIT = process.env.VOICE_RATE_LIMIT || '10000'

const mongoose = require('mongoose')
const request = require('supertest')
const app = require('../../../app')
const User = require('../../../models/User')
const Session = require('../../../models/Session')
const Task = require('../../../models/Task')
const TodoList = require('../../../models/TodoList')
const TodoItem = require('../../../models/TodoItem')
const VoiceCommand = require('../../../models/VoiceCommand')
const AssistantProfile = require('../../../models/AssistantProfile')
const Reminder = require('../../../models/Reminder')

const COLLECTIONS = [Session, Task, TodoList, TodoItem, VoiceCommand, AssistantProfile, Reminder]

const uniqueEmail = (label) => `${label}-${process.pid}-${Date.now()}-${Math.random().toString(16).slice(2, 8)}@example.com`

const readCsrfCookie = (response) => response.headers['set-cookie']?.find((value) => value.startsWith('tm_csrf='))?.split(';')[0].split('=')[1]

const connect = () => mongoose.connect(process.env.MONGODB_URI)

const disconnect = () => mongoose.disconnect()

const agent = () => request.agent(app)

const signupAndLogin = async (client, label = 'user', password = 'StrongPass123') => {
  const email = uniqueEmail(label)
  const csrf = await client.get('/api/auth/csrf')
  const token = readCsrfCookie(csrf)
  const signup = await client.post('/api/auth/signup').set('X-CSRF-Token', token).send({ name: `Test ${label}`, email, password, confirmPassword: password })
  const login = await client.post('/api/auth/login').set('X-CSRF-Token', token).send({ email, password })
  return { client, email, password, userId: signup.body?.data?.user?.id, token: readCsrfCookie(login) || token, signup, login }
}

const cleanupUsers = async (userIds) => {
  const ids = [].concat(userIds).filter(Boolean)
  if (ids.length === 0) return
  await Promise.all(COLLECTIONS.map((Model) => Model.deleteMany({ userId: { $in: ids } })))
  await User.deleteMany({ _id: { $in: ids } })
}

const withCsrf = (req, token) => req.set('X-CSRF-Token', token)

module.exports = {
  app,
  agent,
  readCsrfCookie,
  connect,
  disconnect,
  signupAndLogin,
  cleanupUsers,
  withCsrf,
  uniqueEmail,
  User,
  Session,
  Task,
  TodoList,
  TodoItem,
  VoiceCommand,
  AssistantProfile,
  Reminder,
}
