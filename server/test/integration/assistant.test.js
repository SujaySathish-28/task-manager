process.env.NODE_ENV = 'test'

const test = require('node:test')
const assert = require('node:assert/strict')
const {
  agent,
  cleanupUsers,
  connect,
  disconnect,
  signupAndLogin,
  withCsrf,
  AssistantProfile,
} = require('./helpers/harness')

test.before(async () => { await connect() })
test.after(async () => { await disconnect() })

test('assistant profile defaults are created per account and synchronized', async () => {
  const account = await signupAndLogin(agent(), 'assistant')
  const other = await signupAndLogin(agent(), 'assistant-other')

  const initial = await account.client.get('/api/assistant/profile')
  assert.equal(initial.status, 200)
  assert.equal(initial.body.data.profile.displayName, 'Magnus')
  assert.equal(initial.body.data.profile.wakeWordProfile, 'jarvis')
  assert.equal(initial.body.data.profile.onboardingCompleted, false)
  assert.equal(initial.body.data.profile.voiceEnabled, true)
  assert.deepEqual(initial.body.data.profile.notificationPreferences, {
    taskReminders: true,
    alarms: true,
    todoNudges: false,
    dailySummary: false,
  })
  assert.deepEqual(initial.body.data.profile.supportedWakeWords, ['jarvis'])

  const updated = await withCsrf(account.client.patch('/api/assistant/profile'), account.token).send({
    displayName: '  Nova  ',
    voiceEnabled: false,
    voiceLanguage: 'en-US',
    onboardingCompleted: true,
    notificationPreferences: { alarms: false, dailySummary: true },
  })
  assert.equal(updated.status, 200)
  assert.equal(updated.body.data.profile.displayName, 'Nova')
  assert.equal(updated.body.data.profile.wakeWordProfile, 'jarvis', 'display name must not silently change the wake word')
  assert.equal(updated.body.data.profile.voiceEnabled, false)
  assert.equal(updated.body.data.profile.voiceLanguage, 'en-US')
  assert.equal(updated.body.data.profile.onboardingCompleted, true)
  assert.equal(updated.body.data.profile.notificationPreferences.alarms, false)
  assert.equal(updated.body.data.profile.notificationPreferences.dailySummary, true)
  assert.equal(updated.body.data.profile.notificationPreferences.taskReminders, true)

  const independentWakeWord = await withCsrf(account.client.patch('/api/assistant/profile'), account.token).send({ wakeWordProfile: 'jarvis' })
  assert.equal(independentWakeWord.status, 200)
  assert.equal(independentWakeWord.body.data.profile.displayName, 'Nova')
  assert.equal(independentWakeWord.body.data.profile.wakeWordProfile, 'jarvis')

  const persisted = await account.client.get('/api/assistant/profile')
  assert.equal(persisted.body.data.profile.displayName, 'Nova')
  assert.equal(persisted.body.data.profile.wakeWordProfile, 'jarvis')
  assert.equal(persisted.body.data.profile.onboardingCompleted, true)

  const otherProfile = await other.client.get('/api/assistant/profile')
  assert.equal(otherProfile.body.data.profile.displayName, 'Magnus')
  assert.equal(otherProfile.body.data.profile.onboardingCompleted, false)

  const stored = await AssistantProfile.findOne({ userId: account.userId })
  assert.equal(stored.displayName, 'Nova')
  assert.equal(stored.notificationPreferences.alarms, false)

  await cleanupUsers([account.userId, other.userId])
})

test('assistant profile rejects invalid or unsupported updates', async () => {
  const account = await signupAndLogin(agent(), 'assistant-invalid')

  const cases = [
    [{}, /at least one/],
    [{ displayName: 'A' }, /at least 2/],
    [{ displayName: 'x'.repeat(41) }, /40 characters/],
    [{ wakeWordProfile: 'hal9000' }, /Wake-word profile/],
    [{ wakeWordProfile: 'nova' }, /Wake-word profile/],
    [{ voiceEnabled: 'true' }, /true or false/],
    [{ voiceLanguage: 'not a language' }, /valid language tag/],
    [{ notificationPreferences: { alarms: 'yes' } }, /true or false/],
    [{ notificationPreferences: { unknown: true } }, /Unsupported notification/],
    [{ unexpected: true }, /Unsupported assistant profile field/],
  ]

  for (const [body, pattern] of cases) {
    const response = await withCsrf(account.client.patch('/api/assistant/profile'), account.token).send(body)
    assert.equal(response.status, 422, JSON.stringify(body))
    assert.match(response.body.error.message, pattern)
  }

  const anonymous = await agent().get('/api/assistant/profile')
  assert.equal(anonymous.status, 401)

  const withoutCsrf = await account.client.patch('/api/assistant/profile').send({ displayName: 'No CSRF' })
  assert.equal(withoutCsrf.status, 403)

  await cleanupUsers([account.userId])
})

test('deleting an account removes its assistant profile', async () => {
  const account = await signupAndLogin(agent(), 'assistant-delete')
  await account.client.get('/api/assistant/profile')
  assert.ok(await AssistantProfile.exists({ userId: account.userId }))

  const deleted = await withCsrf(account.client.delete('/api/account'), account.token).send({ password: account.password, confirm: 'DELETE' })
  assert.equal(deleted.status, 200)
  assert.equal(await AssistantProfile.exists({ userId: account.userId }), null)
})
