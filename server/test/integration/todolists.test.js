process.env.NODE_ENV = 'test'

const test = require('node:test')
const assert = require('node:assert/strict')
const { agent, cleanupUsers, connect, disconnect, signupAndLogin, withCsrf, Task, TodoItem } = require('./helpers/harness')

test.before(async () => { await connect() })
test.after(async () => { await disconnect() })

test('to-do lists are created, renamed, listed, and deleted independently of tasks', async () => {
  const account = await signupAndLogin(agent(), 'todo-lifecycle')

  const empty = await account.client.get('/api/todolists')
  assert.equal(empty.status, 200)
  assert.deepEqual(empty.body.data.lists, [])

  const created = await withCsrf(account.client.post('/api/todolists'), account.token).send({ name: 'Shopping' })
  assert.equal(created.status, 201)
  assert.deepEqual(created.body.data.list.progress, { completed: 0, total: 0 })
  const listId = created.body.data.list._id

  const detail = await account.client.get(`/api/todolists/${listId}`)
  assert.deepEqual(detail.body.data.items, [])
  assert.deepEqual(detail.body.data.progress, { completed: 0, total: 0 })

  const renamed = await withCsrf(account.client.patch(`/api/todolists/${listId}`), account.token).send({ name: 'Weekend shopping' })
  assert.equal(renamed.status, 200)
  assert.equal(renamed.body.data.list.name, 'Weekend shopping')

  const invalidRename = await withCsrf(account.client.patch(`/api/todolists/${listId}`), account.token).send({})
  assert.equal(invalidRename.status, 422)

  const longName = await withCsrf(account.client.post('/api/todolists'), account.token).send({ name: 'x'.repeat(101) })
  assert.equal(longName.status, 422)

  const scheduledTask = await withCsrf(account.client.post('/api/tasks'), account.token).send({ title: 'Scheduled task survives' })
  const removed = await withCsrf(account.client.delete(`/api/todolists/${listId}`), account.token)
  assert.equal(removed.status, 200)
  assert.equal((await account.client.get(`/api/todolists/${listId}`)).status, 404)
  assert.equal((await account.client.get(`/api/tasks/${scheduledTask.body.data.task._id}`)).status, 200)

  await cleanupUsers([account.userId])
})

test('to-do items can be added, edited, completed, reopened, and deleted', async () => {
  const account = await signupAndLogin(agent(), 'todo-items')
  const list = await withCsrf(account.client.post('/api/todolists'), account.token).send({ name: 'Chores' })
  const listId = list.body.data.list._id

  const missingTitle = await withCsrf(account.client.post(`/api/todolists/${listId}/items`), account.token).send({})
  assert.equal(missingTitle.status, 422)

  const added = await withCsrf(account.client.post(`/api/todolists/${listId}/items`), account.token).send({ title: 'Wash dishes' })
  assert.equal(added.status, 201)
  assert.equal(added.body.data.item.isCompleted, false)
  const itemId = added.body.data.item._id

  const second = await withCsrf(account.client.post(`/api/todolists/${listId}/items`), account.token).send({ title: 'Vacuum room' })

  const edited = await withCsrf(account.client.patch(`/api/todolists/${listId}/items/${itemId}`), account.token).send({ title: 'Wash and dry dishes' })
  assert.equal(edited.body.data.item.title, 'Wash and dry dishes')

  const completed = await withCsrf(account.client.patch(`/api/todolists/${listId}/items/${itemId}`), account.token).send({ isCompleted: true })
  assert.equal(completed.body.data.item.isCompleted, true)

  const afterComplete = await account.client.get(`/api/todolists/${listId}`)
  assert.deepEqual(afterComplete.body.data.progress, { completed: 1, total: 2 })

  const reopened = await withCsrf(account.client.patch(`/api/todolists/${listId}/items/${itemId}`), account.token).send({ isCompleted: false })
  assert.equal(reopened.body.data.item.isCompleted, false)

  const badId = await withCsrf(account.client.patch(`/api/todolists/${listId}/items/not-an-id`), account.token).send({ isCompleted: true })
  assert.equal(badId.status, 400)

  const missingList = await withCsrf(account.client.post('/api/todolists/not-an-id/items'), account.token).send({ title: 'Orphan' })
  assert.equal(missingList.status, 400)

  const removed = await withCsrf(account.client.delete(`/api/todolists/${listId}/items/${itemId}`), account.token)
  assert.equal(removed.status, 200)
  assert.equal(await TodoItem.exists({ _id: itemId }), null)

  const remaining = await account.client.get(`/api/todolists/${listId}`)
  assert.deepEqual(remaining.body.data.progress, { completed: 0, total: 1 })
  assert.equal(remaining.body.data.items[0]._id, second.body.data.item._id)

  await cleanupUsers([account.userId])
})

test('deleting a list cascades only its own items and leaves other lists intact', async () => {
  const account = await signupAndLogin(agent(), 'todo-cascade')
  const kept = await withCsrf(account.client.post('/api/todolists'), account.token).send({ name: 'Kept list' })
  const doomed = await withCsrf(account.client.post('/api/todolists'), account.token).send({ name: 'Doomed list' })

  const keptItem = await withCsrf(account.client.post(`/api/todolists/${kept.body.data.list._id}/items`), account.token).send({ title: 'Kept item' })
  const doomedItem = await withCsrf(account.client.post(`/api/todolists/${doomed.body.data.list._id}/items`), account.token).send({ title: 'Doomed item' })

  assert.equal((await withCsrf(account.client.delete(`/api/todolists/${doomed.body.data.list._id}`), account.token)).status, 200)

  assert.equal(await TodoItem.exists({ _id: doomedItem.body.data.item._id }), null)
  assert.ok(await TodoItem.exists({ _id: keptItem.body.data.item._id }))
  assert.equal(await Task.countDocuments({ userId: account.userId }), 0)

  await cleanupUsers([account.userId])
})

test('cross-user list and item access is hidden as not found', async () => {
  const owner = await signupAndLogin(agent(), 'todo-owner')
  const stranger = await signupAndLogin(agent(), 'todo-stranger')

  const list = await withCsrf(owner.client.post('/api/todolists'), owner.token).send({ name: 'Private list' })
  const listId = list.body.data.list._id
  const item = await withCsrf(owner.client.post(`/api/todolists/${listId}/items`), owner.token).send({ title: 'Private item' })

  assert.equal((await stranger.client.get(`/api/todolists/${listId}`)).status, 404)
  assert.equal((await stranger.client.get('/api/todolists')).body.data.lists.length, 0)
  assert.equal((await withCsrf(stranger.client.patch(`/api/todolists/${listId}`), stranger.token).send({ name: 'Hijacked' })).status, 404)
  assert.equal((await withCsrf(stranger.client.delete(`/api/todolists/${listId}`), stranger.token)).status, 404)
  assert.equal((await withCsrf(stranger.client.post(`/api/todolists/${listId}/items`), stranger.token).send({ title: 'Injected' })).status, 404)
  assert.equal((await withCsrf(stranger.client.patch(`/api/todolists/${listId}/items/${item.body.data.item._id}`), stranger.token).send({ isCompleted: true })).status, 404)
  assert.equal((await withCsrf(stranger.client.delete(`/api/todolists/${listId}/items/${item.body.data.item._id}`), stranger.token)).status, 404)

  assert.equal((await owner.client.get(`/api/todolists/${listId}`)).status, 200)

  await cleanupUsers([owner.userId, stranger.userId])
})