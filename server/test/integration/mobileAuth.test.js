process.env.NODE_ENV = 'test'

const test = require('node:test')
const assert = require('node:assert/strict')
const request = require('supertest')
const { app, cleanupUsers, connect, disconnect, uniqueEmail } = require('./helpers/harness')

test.before(async () => { await connect() })
test.after(async () => { await disconnect() })

const bearer = (token) => ({ Authorization: `Bearer ${token}` })

test('mobile signup returns a bearer session that can use protected APIs without CSRF', async () => {
  const email = uniqueEmail('mobile-signup')
  const signup = await request(app).post('/api/auth/mobile/signup').send({
    name: 'Mobile User',
    email,
    password: 'StrongPass123',
    confirmPassword: 'StrongPass123',
  })

  assert.equal(signup.status, 201)
  assert.equal(signup.body.success, true)
  assert.equal(signup.body.data.user.email, email)
  assert.equal(signup.body.data.tokenType, 'Bearer')
  assert.equal(typeof signup.body.data.token, 'string')
  assert.ok(signup.body.data.token.length >= 32)
  assert.ok(new Date(signup.body.data.expiresAt) > new Date())

  const token = signup.body.data.token
  const me = await request(app).get('/api/auth/me').set(bearer(token))
  assert.equal(me.status, 200)
  assert.equal(me.body.data.user.email, email)

  const profile = await request(app).get('/api/assistant/profile').set(bearer(token))
  assert.equal(profile.status, 200)
  assert.equal(profile.body.data.profile.displayName, 'Magnus')

  const updatedProfile = await request(app).patch('/api/assistant/profile').set(bearer(token)).send({ displayName: 'Jarvis', onboardingCompleted: true })
  assert.equal(updatedProfile.status, 200)
  assert.equal(updatedProfile.body.data.profile.displayName, 'Jarvis')

  const created = await request(app).post('/api/tasks').set(bearer(token)).send({ title: 'Mobile API task', priority: 'High' })
  assert.equal(created.status, 201)
  assert.equal(created.body.data.task.title, 'Mobile API task')

  const listed = await request(app).get('/api/tasks').set(bearer(token))
  assert.equal(listed.status, 200)
  assert.equal(listed.body.data.tasks.some((task) => task.title === 'Mobile API task'), true)

  const deleted = await request(app).delete(`/api/tasks/${created.body.data.task._id}`).set(bearer(token))
  assert.equal(deleted.status, 200)

  const logout = await request(app).post('/api/auth/mobile/logout').set(bearer(token))
  assert.equal(logout.status, 200)

  const afterLogout = await request(app).get('/api/auth/me').set(bearer(token))
  assert.equal(afterLogout.status, 401)

  await cleanupUsers([signup.body.data.user.id])
})

test('mobile login accepts valid credentials and rejects bad or forged tokens', async () => {
  const email = uniqueEmail('mobile-login')
  const signup = await request(app).post('/api/auth/mobile/signup').send({
    name: 'Mobile Login User',
    email,
    password: 'StrongPass123',
    confirmPassword: 'StrongPass123',
  })
  assert.equal(signup.status, 201)

  const wrongPassword = await request(app).post('/api/auth/mobile/login').send({ email, password: 'WrongPass123' })
  assert.equal(wrongPassword.status, 401)

  const malformed = await request(app).post('/api/auth/mobile/login').send({ email: 'not-an-email', password: 'StrongPass123' })
  assert.equal(malformed.status, 422)

  const login = await request(app).post('/api/auth/mobile/login').send({ email, password: 'StrongPass123' })
  assert.equal(login.status, 200)
  assert.equal(login.body.data.user.id, signup.body.data.user.id)
  assert.equal(typeof login.body.data.token, 'string')

  const forged = await request(app).get('/api/auth/me').set(bearer('forged-token-value'))
  assert.equal(forged.status, 401)

  const bearerWinsOverCookie = await request(app)
    .get('/api/auth/me')
    .set('Cookie', 'tm_session=forged-cookie-value')
    .set(bearer(login.body.data.token))
  assert.equal(bearerWinsOverCookie.status, 200)

  await cleanupUsers([signup.body.data.user.id])
})
