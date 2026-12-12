process.env.NODE_ENV = 'test'

const test = require('node:test')
const assert = require('node:assert/strict')
const { agent, cleanupUsers, connect, disconnect, signupAndLogin, withCsrf } = require('./helpers/harness')

test.before(async () => { await connect() })
test.after(async () => { await disconnect() })

test('dashboard summarises real task counts, today, upcoming, recent, and list progress', async () => {
  const account = await signupAndLogin(agent(), 'dashboard')
  const stranger = await signupAndLogin(agent(), 'dashboard-stranger')

  const pending = await withCsrf(account.client.post('/api/tasks'), account.token).send({ title: 'Dashboard pending', priority: 'High' })
  const completed = await withCsrf(account.client.post('/api/tasks'), account.token).send({ title: 'Dashboard completed' })
  await withCsrf(account.client.patch(`/api/tasks/${completed.body.data.task._id}`), account.token).send({ status: 'Completed' })

  const now = new Date()
  const later = new Date(now.getTime() + 3 * 24 * 60 * 60 * 1000)
  const past = new Date(now.getTime() - 3 * 24 * 60 * 60 * 1000)
  await withCsrf(account.client.post('/api/tasks'), account.token).send({ title: 'Upcoming task', dueDateTime: later.toISOString() })
  await withCsrf(account.client.post('/api/tasks'), account.token).send({ title: 'Overdue task', dueDateTime: past.toISOString() })

  const list = await withCsrf(account.client.post('/api/todolists'), account.token).send({ name: 'Dashboard list' })
  const item = await withCsrf(account.client.post(`/api/todolists/${list.body.data.list._id}/items`), account.token).send({ title: 'Dashboard item' })
  await withCsrf(account.client.post(`/api/todolists/${list.body.data.list._id}/items`), account.token).send({ title: 'Dashboard item 2' })
  await withCsrf(account.client.patch(`/api/todolists/${list.body.data.list._id}/items/${item.body.data.item._id}`), account.token).send({ isCompleted: true })

  await withCsrf(stranger.client.post('/api/tasks'), stranger.token).send({ title: 'Stranger task' })

  const response = await account.client.get('/api/dashboard')
  assert.equal(response.status, 200)

  const { tasks, today, upcoming, recent, todoLists } = response.body.data
  assert.equal(tasks.total, 4)
  assert.equal(tasks.pending, 3)
  assert.equal(tasks.completed, 1)
  assert.equal(tasks.inProgress, 0)

  assert.ok(Array.isArray(today))
  assert.ok(today.every((task) => task.userId === account.userId))

  assert.ok(upcoming.some((task) => task.title === 'Upcoming task'))
  assert.ok(!upcoming.some((task) => task.title === 'Dashboard completed'))

  assert.ok(recent.some((task) => task._id === pending.body.data.task._id))
  assert.ok(recent.every((task) => task.title !== 'Stranger task'))

  assert.equal(todoLists.length, 1)
  assert.deepEqual(todoLists[0].progress, { completed: 1, total: 2 })

  await cleanupUsers([account.userId, stranger.userId])
})

test('dashboard returns empty collections for a brand new account', async () => {
  const account = await signupAndLogin(agent(), 'dashboard-empty')
  const response = await account.client.get('/api/dashboard')

  assert.equal(response.status, 200)
  assert.deepEqual(response.body.data.tasks, { total: 0, pending: 0, inProgress: 0, completed: 0 })
  assert.deepEqual(response.body.data.today, [])
  assert.deepEqual(response.body.data.upcoming, [])
  assert.deepEqual(response.body.data.recent, [])
  assert.deepEqual(response.body.data.todoLists, [])

  await cleanupUsers([account.userId])
})