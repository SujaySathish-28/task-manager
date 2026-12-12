process.env.NODE_ENV = 'test'

const test = require('node:test')
const assert = require('node:assert/strict')
const bcrypt = require('bcryptjs')
const { agent, cleanupUsers, connect, disconnect, readCsrfCookie, signupAndLogin, uniqueEmail, withCsrf, Session, Task, TodoList, TodoItem, User } = require('./helpers/harness')

test.before(async () => { await connect() })
test.after(async () => { await disconnect() })

test('profile name can be updated and is rejected when invalid', async () => {
  const account = await signupAndLogin(agent(), 'profile')
  const original = await account.client.get('/api/auth/me')
  assert.equal(original.body.data.user.name, 'Test profile')

  const tooShort = await withCsrf(account.client.patch('/api/account/profile'), account.token).send({ name: 'A' })
  assert.equal(tooShort.status, 422)

  const tooLong = await withCsrf(account.client.patch('/api/account/profile'), account.token).send({ name: 'x'.repeat(81) })
  assert.equal(tooLong.status, 422)

  const missingCsrf = await account.client.patch('/api/account/profile').send({ name: 'Renamed User' })
  assert.equal(missingCsrf.status, 403)

  const updated = await withCsrf(account.client.patch('/api/account/profile'), account.token).send({ name: '  Renamed User  ' })
  assert.equal(updated.status, 200)
  assert.equal(updated.body.data.user.name, 'Renamed User')
  assert.equal(updated.body.data.user.id, account.userId)

  const persisted = await User.findById(account.userId)
  assert.equal(persisted.name, 'Renamed User')

  await cleanupUsers([account.userId])
})

test('email can be changed with the correct password and cannot be stolen or duplicated', async () => {
  const account = await signupAndLogin(agent(), 'email')
  const other = await signupAndLogin(agent(), 'email-other')
  const newEmail = uniqueEmail('email-new')

  const missingPassword = await withCsrf(account.client.patch('/api/account/email'), account.token).send({ email: newEmail })
  assert.equal(missingPassword.status, 422)

  const wrongPassword = await withCsrf(account.client.patch('/api/account/email'), account.token).send({ email: newEmail, password: 'WrongPass123' })
  assert.equal(wrongPassword.status, 403)

  const sameAsCurrent = await withCsrf(account.client.patch('/api/account/email'), account.token).send({ email: account.email, password: account.password })
  assert.equal(sameAsCurrent.status, 422)

  const taken = await withCsrf(account.client.patch('/api/account/email'), account.token).send({ email: other.email, password: account.password })
  assert.equal(taken.status, 409)

  const malformed = await withCsrf(account.client.patch('/api/account/email'), account.token).send({ email: 'bad-email', password: account.password })
  assert.equal(malformed.status, 422)

  const updated = await withCsrf(account.client.patch('/api/account/email'), account.token).send({ email: `  ${newEmail.toUpperCase()}  `, password: account.password })
  assert.equal(updated.status, 200)
  assert.equal(updated.body.data.user.email, newEmail)

  const stillAuthenticated = await account.client.get('/api/auth/me')
  assert.equal(stillAuthenticated.body.data.user.email, newEmail)

  const oldLogin = await agent().post('/api/auth/login').set('X-CSRF-Token', account.token).send({ email: account.email, password: account.password })
  assert.notEqual(oldLogin.status, 200)

  await cleanupUsers([account.userId, other.userId])
})

test('password change requires the current password, matches confirmation, and revokes other sessions', async () => {
  const account = await signupAndLogin(agent(), 'password')
  const secondDevice = agent()
  const secondCsrf = readCsrfCookie(await secondDevice.get('/api/auth/csrf'))
  const secondLogin = await secondDevice.post('/api/auth/login').set('X-CSRF-Token', secondCsrf).send({ email: account.email, password: account.password })
  assert.equal(secondLogin.status, 200)
  assert.ok(await Session.countDocuments({ userId: account.userId }) >= 2)

  const wrongCurrent = await withCsrf(account.client.patch('/api/account/password'), account.token).send({ currentPassword: 'WrongPass123', newPassword: 'NewStrong123', confirmPassword: 'NewStrong123' })
  assert.equal(wrongCurrent.status, 403)

  const mismatch = await withCsrf(account.client.patch('/api/account/password'), account.token).send({ currentPassword: account.password, newPassword: 'NewStrong123', confirmPassword: 'OtherStrong123' })
  assert.equal(mismatch.status, 422)

  const tooShort = await withCsrf(account.client.patch('/api/account/password'), account.token).send({ currentPassword: account.password, newPassword: 'short', confirmPassword: 'short' })
  assert.equal(tooShort.status, 422)

  const unchanged = await withCsrf(account.client.patch('/api/account/password'), account.token).send({ currentPassword: account.password, newPassword: account.password, confirmPassword: account.password })
  assert.equal(unchanged.status, 422)

  const changed = await withCsrf(account.client.patch('/api/account/password'), account.token).send({ currentPassword: account.password, newPassword: 'NewStrong123', confirmPassword: 'NewStrong123' })
  assert.equal(changed.status, 200)

  const stored = await User.findById(account.userId).select('+passwordHash')
  assert.equal(await bcrypt.compare('NewStrong123', stored.passwordHash), true)
  assert.equal(await bcrypt.compare(account.password, stored.passwordHash), false)

  assert.equal(await Session.countDocuments({ userId: account.userId }), 1)
  assert.equal((await account.client.get('/api/auth/me')).status, 200)

  const loginAttempt = async (password) => {
    const fresh = agent()
    const freshCsrf = readCsrfCookie(await fresh.get('/api/auth/csrf'))
    return fresh.post('/api/auth/login').set('X-CSRF-Token', freshCsrf).send({ email: account.email, password })
  }

  const oldPasswordLogin = await loginAttempt(account.password)
  assert.equal(oldPasswordLogin.status, 401)

  const newPasswordLogin = await loginAttempt('NewStrong123')
  assert.equal(newPasswordLogin.status, 200)

  await cleanupUsers([account.userId])
})

test('account deletion requires confirmation and cascades every owned record', async () => {
  const account = await signupAndLogin(agent(), 'delete')
  const stranger = await signupAndLogin(agent(), 'delete-stranger')

  const task = await withCsrf(account.client.post('/api/tasks'), account.token).send({ title: 'Doomed task' })
  const list = await withCsrf(account.client.post('/api/todolists'), account.token).send({ name: 'Doomed list' })
  const item = await withCsrf(account.client.post(`/api/todolists/${list.body.data.list._id}/items`), account.token).send({ title: 'Doomed item' })
  const strangerTask = await withCsrf(stranger.client.post('/api/tasks'), stranger.token).send({ title: 'Survivor task' })

  const missingPassword = await withCsrf(account.client.delete('/api/account'), account.token).send({ confirm: 'DELETE' })
  assert.equal(missingPassword.status, 422)

  const wrongPassword = await withCsrf(account.client.delete('/api/account'), account.token).send({ password: 'WrongPass123', confirm: 'DELETE' })
  assert.equal(wrongPassword.status, 403)

  const missingConfirm = await withCsrf(account.client.delete('/api/account'), account.token).send({ password: account.password })
  assert.equal(missingConfirm.status, 422)

  const missingCsrf = await account.client.delete('/api/account').send({ password: account.password, confirm: 'DELETE' })
  assert.equal(missingCsrf.status, 403)

  const deleted = await withCsrf(account.client.delete('/api/account'), account.token).send({ password: account.password, confirm: 'DELETE' })
  assert.equal(deleted.status, 200)

  assert.equal(await User.exists({ _id: account.userId }), null)
  assert.equal(await Session.exists({ userId: account.userId }), null)
  assert.equal(await Task.exists({ _id: task.body.data.task._id }), null)
  assert.equal(await TodoList.exists({ _id: list.body.data.list._id }), null)
  assert.equal(await TodoItem.exists({ _id: item.body.data.item._id }), null)

  assert.equal((await account.client.get('/api/auth/me')).status, 401)
  assert.ok(await Task.exists({ _id: strangerTask.body.data.task._id }))

  await cleanupUsers([stranger.userId])
})