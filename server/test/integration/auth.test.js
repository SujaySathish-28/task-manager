process.env.NODE_ENV = 'test'

const test = require('node:test')
const assert = require('node:assert/strict')
const bcrypt = require('bcryptjs')
const { agent, app, cleanupUsers, connect, disconnect, readCsrfCookie, signupAndLogin, uniqueEmail, withCsrf, User } = require('./helpers/harness')

test.before(async () => { await connect() })
test.after(async () => { await disconnect() })

test('health endpoint reports readiness without authentication', async () => {
  const response = await agent().get('/api/health')
  assert.equal(response.status, 200)
  assert.equal(response.body.status, 'ok')
  assert.ok(app)
})

test('signup validates input, rejects duplicates, and hashes passwords', async (t) => {
  const client = agent()
  const csrf = await client.get('/api/auth/csrf')
  const token = readCsrfCookie(csrf)

  const shortName = await client.post('/api/auth/signup').set('X-CSRF-Token', token).send({ name: 'A', email: uniqueEmail('short'), password: 'StrongPass123', confirmPassword: 'StrongPass123' })
  assert.equal(shortName.status, 422)

  const badEmail = await client.post('/api/auth/signup').set('X-CSRF-Token', token).send({ name: 'Valid Name', email: 'not-an-email', password: 'StrongPass123', confirmPassword: 'StrongPass123' })
  assert.equal(badEmail.status, 422)

  const shortPassword = await client.post('/api/auth/signup').set('X-CSRF-Token', token).send({ name: 'Valid Name', email: uniqueEmail('weak'), password: 'short', confirmPassword: 'short' })
  assert.equal(shortPassword.status, 422)

  const longName = await client.post('/api/auth/signup').set('X-CSRF-Token', token).send({ name: 'x'.repeat(81), email: uniqueEmail('long-name'), password: 'StrongPass123', confirmPassword: 'StrongPass123' })
  assert.equal(longName.status, 422)

  const longPassword = await client.post('/api/auth/signup').set('X-CSRF-Token', token).send({ name: 'Valid Name', email: uniqueEmail('long-password'), password: 'x'.repeat(73), confirmPassword: 'x'.repeat(73) })
  assert.equal(longPassword.status, 422)

  const objectName = await client.post('/api/auth/signup').set('X-CSRF-Token', token).send({ name: { not: 'a string' }, email: uniqueEmail('object-name'), password: 'StrongPass123', confirmPassword: 'StrongPass123' })
  assert.equal(objectName.status, 422)

  const mismatch = await client.post('/api/auth/signup').set('X-CSRF-Token', token).send({ name: 'Valid Name', email: uniqueEmail('mismatch'), password: 'StrongPass123', confirmPassword: 'Different123' })
  assert.equal(mismatch.status, 422)

  const missingCsrf = await client.post('/api/auth/signup').send({ name: 'Valid Name', email: uniqueEmail('nocsrf'), password: 'StrongPass123', confirmPassword: 'StrongPass123' })
  assert.equal(missingCsrf.status, 403)

  const email = uniqueEmail('signup')
  const created = await client.post('/api/auth/signup').set('X-CSRF-Token', token).send({ name: 'Ada Lovelace', email, password: 'StrongPass123', confirmPassword: 'StrongPass123' })
  assert.equal(created.status, 201)
  assert.equal(created.body.success, true)
  assert.equal(created.body.data.user.email, email)
  assert.equal(Object.prototype.hasOwnProperty.call(created.body.data.user, 'passwordHash'), false)

  const duplicate = await client.post('/api/auth/signup').set('X-CSRF-Token', token).send({ name: 'Ada Lovelace', email, password: 'StrongPass123', confirmPassword: 'StrongPass123' })
  assert.equal(duplicate.status, 409)

  const stored = await User.findById(created.body.data.user.id).select('+passwordHash')
  assert.match(stored.passwordHash, /^\$2[aby]\$/)
  assert.equal(await bcrypt.compare('StrongPass123', stored.passwordHash), true)

  await cleanupUsers([created.body.data.user.id])
  t.diagnostic('signup validated and duplicate rejected')
})

test('login rejects bad credentials, sets an HttpOnly session cookie, and logout clears it', async () => {
  const client = agent()
  const csrf = await client.get('/api/auth/csrf')
  const token = readCsrfCookie(csrf)
  const email = uniqueEmail('login')
  await client.post('/api/auth/signup').set('X-CSRF-Token', token).send({ name: 'Login User', email, password: 'StrongPass123', confirmPassword: 'StrongPass123' })

  const wrongPassword = await client.post('/api/auth/login').set('X-CSRF-Token', token).send({ email, password: 'WrongPass123' })
  assert.equal(wrongPassword.status, 401)

  const unknownUser = await client.post('/api/auth/login').set('X-CSRF-Token', token).send({ email: uniqueEmail('ghost'), password: 'StrongPass123' })
  assert.equal(unknownUser.status, 401)

  const login = await client.post('/api/auth/login').set('X-CSRF-Token', token).send({ email, password: 'StrongPass123' })
  assert.equal(login.status, 200)
  assert.equal(login.body.data.user.email, email)

  const sessionCookie = login.headers['set-cookie'].find((value) => value.startsWith('tm_session='))
  assert.match(sessionCookie, /HttpOnly/)

  const me = await client.get('/api/auth/me')
  assert.equal(me.status, 200)
  assert.equal(me.body.data.user.email, email)

  const csrfToken = readCsrfCookie(login) || token
  const logout = await withCsrf(client.post('/api/auth/logout'), csrfToken)
  assert.equal(logout.status, 200)

  const afterLogout = await client.get('/api/auth/me')
  assert.equal(afterLogout.status, 401)
})

test('me derives identity only from a verified session cookie', async () => {
  const account = await signupAndLogin(agent(), 'me')

  const anonymous = await agent().get('/api/auth/me')
  assert.equal(anonymous.status, 401)

  const forged = await agent().get('/api/auth/me').set('Cookie', 'tm_session=forged-token-value')
  assert.equal(forged.status, 401)

  assert.equal((await account.client.get('/api/auth/me')).body.data.user.id, account.userId)

  await cleanupUsers([account.userId])
})

test('protected routes reject anonymous callers', async () => {
  for (const route of ['/api/dashboard', '/api/tasks', '/api/todolists', '/api/account']) {
    const response = await agent().get(route)
    assert.equal(response.status, 401, `expected 401 for ${route}`)
  }

  const anonymousPatch = agent()
  const csrf = readCsrfCookie(await anonymousPatch.get('/api/auth/csrf'))
  const withoutCsrf = await anonymousPatch.patch('/api/account/profile').send({ name: 'Should Not Work' })
  assert.equal(withoutCsrf.status, 403, 'state-changing requests are rejected before authentication')

  const withCsrf = await anonymousPatch.patch('/api/account/profile').set('X-CSRF-Token', csrf).send({ name: 'Should Not Work' })
  assert.equal(withCsrf.status, 401)
})