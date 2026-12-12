process.env.NODE_ENV = 'test'

const test = require('node:test')
const assert = require('node:assert/strict')
const { agent, cleanupUsers, connect, disconnect, signupAndLogin, withCsrf, VoiceCommand } = require('./helpers/harness')

test.before(async () => { await connect() })
test.after(async () => { await disconnect() })

const postCommand = (account, payload) => withCsrf(account.client.post('/api/voice/command'), account.token).send(payload)

test('voice commands require authentication and a transcript or structured command', async () => {
  const account = await signupAndLogin(agent(), 'voice-auth')

  assert.equal((await agent().post('/api/voice/command').send({ transcript: 'Create a task named Anon' })).status, 401)
  assert.equal((await postCommand(account, {})).status, 422)
  assert.equal((await postCommand(account, { command: { action: 'drop_database', target: 'task', needsClarification: false }, confirmed: true })).status, 422)
  assert.equal((await postCommand(account, { command: { action: 'create_task', target: 'task', needsClarification: false } })).status, 422)
  assert.equal((await postCommand(account, { transcript: 'x', commandId: { bad: true } })).status, 422)

  await cleanupUsers([account.userId])
})

test('a transcript is previewed before it executes', async () => {
  const account = await signupAndLogin(agent(), 'voice-preview')

  const preview = await postCommand(account, { transcript: 'Create a task named Voice preview task' })
  assert.equal(preview.status, 200)
  assert.equal(preview.body.data.requiresConfirmation, true)
  assert.equal(preview.body.data.needsClarification, false)
  assert.equal(preview.body.data.command.action, 'create_task')
  assert.equal(preview.body.data.command.title, 'Voice preview task')
  assert.equal(preview.body.data.result, null)

  assert.equal((await account.client.get('/api/tasks')).body.data.tasks.length, 0)

  const commandId = `preview-${Date.now()}`
  const executed = await postCommand(account, { command: preview.body.data.command, confirmed: true, commandId })
  assert.equal(executed.status, 200)
  assert.equal(executed.body.data.result.data.task.title, 'Voice preview task')

  const listed = await account.client.get('/api/tasks')
  assert.equal(listed.body.data.tasks.length, 1)

  await cleanupUsers([account.userId])
})

test('command ids prevent duplicate execution on retry', async () => {
  const account = await signupAndLogin(agent(), 'voice-idempotent')
  const command = { action: 'create_task', target: 'task', title: 'Idempotent task', needsClarification: false }
  const commandId = `retry-${Date.now()}`

  const first = await postCommand(account, { command, confirmed: true, commandId })
  assert.equal(first.status, 200)
  assert.equal((await account.client.get('/api/tasks')).body.data.tasks.length, 1)

  const second = await postCommand(account, { command, confirmed: true, commandId })
  assert.equal(second.status, 200)
  assert.equal((await account.client.get('/api/tasks')).body.data.tasks.length, 1)
  assert.equal(await VoiceCommand.countDocuments({ userId: account.userId, commandId }), 1)

  await cleanupUsers([account.userId])
})

test('a voice update only changes the supplied fields', async () => {
  const account = await signupAndLogin(agent(), 'voice-update-fields')
  const created = await postCommand(account, { command: { action: 'create_task', target: 'task', title: 'Keep state', priority: 'High', needsClarification: false }, confirmed: true, commandId: `update-seed-${Date.now()}` })
  const taskId = created.body.data.result.data.task._id
  await withCsrf(account.client.patch(`/api/tasks/${taskId}`), account.token).send({ status: 'In Progress' })

  const dueDateTime = new Date(Date.now() + 24 * 60 * 60 * 1000).toISOString()
  const updated = await postCommand(account, { command: { action: 'update_task', target: 'task', targetItemId: taskId, dueDateTime, needsClarification: false }, confirmed: true, commandId: `update-${Date.now()}` })
  assert.equal(updated.status, 200)
  const task = updated.body.data.result.data.task
  assert.equal(task.priority, 'High')
  assert.equal(task.status, 'In Progress')
  assert.equal(new Date(task.dueDateTime).toISOString(), dueDateTime)

  await cleanupUsers([account.userId])
})

test('concurrent confirmations with the same command id execute once', async () => {
  const account = await signupAndLogin(agent(), 'voice-concurrent')
  const command = { action: 'create_task', target: 'task', title: 'Only once task', needsClarification: false }
  const commandId = `concurrent-${Date.now()}`

  const responses = await Promise.all([
    postCommand(account, { command, confirmed: true, commandId }),
    postCommand(account, { command, confirmed: true, commandId }),
  ])
  assert.deepEqual(responses.map((response) => response.status), [200, 200])
  assert.equal((await account.client.get('/api/tasks')).body.data.tasks.length, 1)
  assert.equal(await VoiceCommand.countDocuments({ userId: account.userId, commandId }), 1)

  await cleanupUsers([account.userId])
})

test('deletions are previewed and only run once confirmed', async () => {
  const account = await signupAndLogin(agent(), 'voice-delete')
  const created = await postCommand(account, { command: { action: 'create_task', target: 'task', title: 'Disposable task', needsClarification: false }, confirmed: true, commandId: `seed-${Date.now()}` })
  const taskId = created.body.data.result.data.task._id

  const unconfirmed = await postCommand(account, { command: { action: 'delete_task', target: 'task', title: 'Disposable task', needsClarification: false } })
  assert.equal(unconfirmed.body.data.requiresConfirmation, true)
  assert.equal(unconfirmed.body.data.result, null)
  assert.equal((await account.client.get(`/api/tasks/${taskId}`)).status, 200)

  const confirmed = await postCommand(account, { command: { action: 'delete_task', target: 'task', title: 'Disposable task', needsClarification: false }, confirmed: true, commandId: `delete-${Date.now()}` })
  assert.equal(confirmed.body.data.requiresConfirmation, false)
  assert.equal((await account.client.get(`/api/tasks/${taskId}`)).status, 404)

  await cleanupUsers([account.userId])
})

test('voice commands never reach another user records', async () => {
  const owner = await signupAndLogin(agent(), 'voice-owner')
  const stranger = await signupAndLogin(agent(), 'voice-stranger')

  const created = await postCommand(owner, { command: { action: 'create_task', target: 'task', title: 'Owner only task', needsClarification: false }, confirmed: true, commandId: `owner-${Date.now()}` })
  const taskId = created.body.data.result.data.task._id

  const strangerDelete = await postCommand(stranger, { command: { action: 'delete_task', target: 'task', targetItemId: taskId, needsClarification: false }, confirmed: true, commandId: `stranger-${Date.now()}` })
  assert.equal(strangerDelete.status, 404, "another user's task is never found or deleted")
  assert.equal((await owner.client.get(`/api/tasks/${taskId}`)).status, 200)
  assert.equal((await stranger.client.get(`/api/tasks/${taskId}`)).status, 404)

  await cleanupUsers([owner.userId, stranger.userId])
})

test('voice to-do commands create lists and items', async () => {
  const account = await signupAndLogin(agent(), 'voice-todo')

  const list = await postCommand(account, { command: { action: 'create_todo_list', target: 'todo_list', listName: 'Voice list', needsClarification: false }, confirmed: true, commandId: `list-${Date.now()}` })
  assert.equal(list.status, 200)

  const item = await postCommand(account, { command: { action: 'add_todo_item', target: 'todo_item', listName: 'Voice list', title: 'Voice item', needsClarification: false }, confirmed: true, commandId: `item-${Date.now()}` })
  assert.equal(item.status, 200)

  const lists = await account.client.get('/api/todolists')
  assert.equal(lists.body.data.lists.length, 1)
  assert.deepEqual(lists.body.data.lists[0].progress, { completed: 0, total: 1 })

  await cleanupUsers([account.userId])
})

test('a command missing required detail asks for clarification instead of guessing', async () => {
  const account = await signupAndLogin(agent(), 'voice-clarify')

  const response = await postCommand(account, { command: { action: 'create_task', target: 'task', needsClarification: true, clarificationQuestion: 'What should the task be called?' } })
  assert.equal(response.status, 200)
  assert.equal(response.body.data.needsClarification, true)
  assert.equal(response.body.data.requiresConfirmation, false)
  assert.equal(response.body.data.command.clarificationQuestion, 'What should the task be called?')
  assert.equal((await account.client.get('/api/tasks')).body.data.tasks.length, 0)

  await cleanupUsers([account.userId])
})