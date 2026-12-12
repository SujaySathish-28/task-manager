const assert = require('node:assert/strict')
const test = require('node:test')
const { agent, connect, disconnect, signupAndLogin, cleanupUsers, withCsrf, uniqueEmail } = require('./helpers/harness')
const Task = require('../../models/Task')

test('reminder integration flow', async (t) => {
  await connect()
  t.after(async () => { await disconnect() })
  const client = agent()
  const auth = await signupAndLogin(client, 'reminder')
  t.after(async () => { await cleanupUsers(auth.userId) })
  const remindAt = new Date(Date.now() + 3600000).toISOString()
  const created = await withCsrf(client.post('/api/reminders'), auth.token).send({ title: 'Buy milk', remindAt, notes: '2%', recurrence: { type: 'none', interval: 1 } })
  assert.equal(created.status, 201)
  const id = created.body.data.reminder.id

  const list = await client.get('/api/reminders')
  assert.equal(list.status, 200)
  assert.ok(list.body.data.reminders.some((r) => r.id === id))

  const updated = await withCsrf(client.patch(`/api/reminders/${id}`), auth.token).send({ completed: true })
  assert.equal(updated.status, 200)
  assert.equal(updated.body.data.reminder.completed, true)
  assert.ok(updated.body.data.reminder.completedAt)

  const deleted = await withCsrf(client.delete(`/api/reminders/${id}`), auth.token)
  assert.equal(deleted.status, 200)
})

test('reminder requires owned task and validates payload', async (t) => {
  await connect()
  t.after(async () => { await disconnect() })
  const a = await signupAndLogin(agent(), 'remindera')
  const b = await signupAndLogin(agent(), 'reminderb')
  t.after(async () => { await cleanupUsers([a.userId, b.userId]) })
  const task = await Task.create({ userId: a.userId, title: 'A task' })
  t.after(async () => { await Task.deleteMany({ _id: task._id }) })

  const forbidden = await withCsrf(b.client.post('/api/reminders'), b.token).send({ title: 'x', remindAt: new Date().toISOString(), taskId: String(task._id) })
  assert.equal(forbidden.status, 404)

  const bad = await withCsrf(a.client.post('/api/reminders'), a.token).send({ title: '', remindAt: 'nope' })
  assert.equal(bad.status, 422)
})

test('reminder mobile bearer auth works', async (t) => {
  await connect()
  t.after(async () => { await disconnect() })
  const client = agent()
  const email = uniqueEmail('remindermobile')
  const password = 'StrongPass123'
  const signup = await client.post('/api/auth/mobile/signup').send({ name: 'Mobile', email, password, confirmPassword: password })
  assert.equal(signup.status, 201)
  const token = signup.body.data.token
  const userId = signup.body.data.user.id
  t.after(async () => { await cleanupUsers(userId) })
  const created = await agent().post('/api/reminders').set('Authorization', `Bearer ${token}`).send({ title: 'Push', remindAt: new Date(Date.now() + 600000).toISOString() })
  assert.equal(created.status, 201)
})
