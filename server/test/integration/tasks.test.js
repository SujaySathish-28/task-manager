process.env.NODE_ENV = 'test'

const test = require('node:test')
const assert = require('node:assert/strict')
const { agent, cleanupUsers, connect, disconnect, signupAndLogin, withCsrf } = require('./helpers/harness')

test.before(async () => { await connect() })
test.after(async () => { await disconnect() })

test('task CRUD is scoped to the authenticated owner', async () => {
  const owner = await signupAndLogin(agent(), 'task-owner')
  const stranger = await signupAndLogin(agent(), 'task-stranger')

  const created = await withCsrf(owner.client.post('/api/tasks'), owner.token).send({ title: 'Study for exam', priority: 'High', description: 'Revise chapter 4' })
  assert.equal(created.status, 201)
  const taskId = created.body.data.task._id

  const fetched = await owner.client.get(`/api/tasks/${taskId}`)
  assert.equal(fetched.status, 200)
  assert.equal(fetched.body.data.task.title, 'Study for exam')

  const patched = await withCsrf(owner.client.patch(`/api/tasks/${taskId}`), owner.token).send({ status: 'Completed' })
  assert.equal(patched.body.data.task.status, 'Completed')

  const renamed = await withCsrf(owner.client.patch(`/api/tasks/${taskId}`), owner.token).send({ title: 'Study for finals' })
  assert.equal(renamed.body.data.task.title, 'Study for finals')

  assert.equal((await stranger.client.get(`/api/tasks/${taskId}`)).status, 404)
  assert.equal((await withCsrf(stranger.client.patch(`/api/tasks/${taskId}`), stranger.token).send({ title: 'Hijacked' })).status, 404)
  assert.equal((await withCsrf(stranger.client.delete(`/api/tasks/${taskId}`), stranger.token)).status, 404)
  assert.equal((await owner.client.get(`/api/tasks/${taskId}`)).status, 200)

  const removed = await withCsrf(owner.client.delete(`/api/tasks/${taskId}`), owner.token)
  assert.equal(removed.status, 200)
  assert.equal((await owner.client.get(`/api/tasks/${taskId}`)).status, 404)

  await cleanupUsers([owner.userId, stranger.userId])
})

test('task validation rejects invalid enums, dates, and identifiers', async () => {
  const account = await signupAndLogin(agent(), 'task-validation')

  const badPriority = await withCsrf(account.client.post('/api/tasks'), account.token).send({ title: 'Bad priority', priority: 'Urgent' })
  assert.equal(badPriority.status, 422)

  const missingTitle = await withCsrf(account.client.post('/api/tasks'), account.token).send({ priority: 'High' })
  assert.equal(missingTitle.status, 422)

  const longTitle = await withCsrf(account.client.post('/api/tasks'), account.token).send({ title: 'x'.repeat(161) })
  assert.equal(longTitle.status, 422)

  const badDate = await withCsrf(account.client.post('/api/tasks'), account.token).send({ title: 'Bad date', dueDateTime: 'not-a-date' })
  assert.equal(badDate.status, 422)

  const longDescription = await withCsrf(account.client.post('/api/tasks'), account.token).send({ title: 'Long description', description: 'x'.repeat(2001) })
  assert.equal(longDescription.status, 422)

  const invalidDescription = await withCsrf(account.client.post('/api/tasks'), account.token).send({ title: 'Invalid description', description: { bad: true } })
  assert.equal(invalidDescription.status, 422)

  assert.equal((await account.client.get('/api/tasks/not-a-valid-id')).status, 400)

  await cleanupUsers([account.userId])
})

test('task listing filters by status, priority, search, and date range', async () => {
  const account = await signupAndLogin(agent(), 'task-filter')

  const pending = await withCsrf(account.client.post('/api/tasks'), account.token).send({ title: 'Pending study', priority: 'High' })
  const completed = await withCsrf(account.client.post('/api/tasks'), account.token).send({ title: 'Completed gym', priority: 'Low' })
  const dated = await withCsrf(account.client.post('/api/tasks'), account.token).send({ title: 'Dated review', dueDateTime: '2026-10-11T09:00:00.000Z' })
  await withCsrf(account.client.patch(`/api/tasks/${completed.body.data.task._id}`), account.token).send({ status: 'Completed' })

  const all = await account.client.get('/api/tasks')
  assert.equal(all.body.data.tasks.length, 3)

  const byStatus = await account.client.get('/api/tasks?status=Pending')
  assert.equal(byStatus.body.data.tasks.length, 2)
  assert.ok(byStatus.body.data.tasks.every((task) => task.status === 'Pending'))

  const byPriority = await account.client.get('/api/tasks?priority=High')
  assert.ok(byPriority.body.data.tasks.every((task) => task.priority === 'High'))

  const bySearch = await account.client.get('/api/tasks?search=study')
  assert.equal(bySearch.body.data.tasks.length, 1)
  assert.equal(bySearch.body.data.tasks[0]._id, pending.body.data.task._id)

  const byRange = await account.client.get('/api/tasks?dateFrom=2026-10-10&dateTo=2026-10-12')
  assert.equal(byRange.body.data.tasks.length, 1)
  assert.equal(byRange.body.data.tasks[0]._id, dated.body.data.task._id)

  const badStatus = await account.client.get('/api/tasks?status=Nonsense')
  assert.equal(badStatus.status, 422)

  const reversedRange = await account.client.get('/api/tasks?dateFrom=2026-10-12&dateTo=2026-10-10')
  assert.equal(reversedRange.status, 422)

  await cleanupUsers([account.userId])
})

test('one user never sees another user tasks in a listing', async () => {
  const owner = await signupAndLogin(agent(), 'task-list-owner')
  const stranger = await signupAndLogin(agent(), 'task-list-stranger')

  await withCsrf(owner.client.post('/api/tasks'), owner.token).send({ title: 'Owner private task' })
  await withCsrf(stranger.client.post('/api/tasks'), stranger.token).send({ title: 'Stranger private task' })

  const ownerList = await owner.client.get('/api/tasks')
  assert.equal(ownerList.body.data.tasks.length, 1)
  assert.equal(ownerList.body.data.tasks[0].title, 'Owner private task')

  const strangerList = await stranger.client.get('/api/tasks')
  assert.equal(strangerList.body.data.tasks.length, 1)
  assert.equal(strangerList.body.data.tasks[0].title, 'Stranger private task')

  await cleanupUsers([owner.userId, stranger.userId])
})