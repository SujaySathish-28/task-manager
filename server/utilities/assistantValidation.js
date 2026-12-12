const { createError } = require('./response')

const supportedWakeWords = Object.freeze(['magnus', 'jarvis', 'nova', 'friday', 'athena'])
const notificationPreferenceKeys = Object.freeze(['taskReminders', 'alarms', 'todoNudges', 'dailySummary'])
const allowedProfileFields = new Set([
  'displayName',
  'wakeWordProfile',
  'voiceEnabled',
  'voiceRepliesEnabled',
  'voiceLanguage',
  'notificationPreferences',
  'onboardingCompleted',
])

const defaultNotificationPreferences = () => ({ taskReminders: true, alarms: true, todoNudges: false, dailySummary: false })

const defaultAssistantProfile = () => ({
  displayName: 'Magnus',
  wakeWordProfile: 'magnus',
  voiceEnabled: true,
  voiceRepliesEnabled: true,
  voiceLanguage: 'en',
  notificationPreferences: defaultNotificationPreferences(),
  onboardingCompleted: false,
})

const isPlainObject = (value) => Boolean(value) && typeof value === 'object' && !Array.isArray(value)

const validateDisplayName = (value) => {
  if (typeof value !== 'string') throw createError('Assistant name must be a string.', 422)
  const trimmed = value.trim()
  if (trimmed.length < 2) throw createError('Assistant name must be at least 2 characters.', 422)
  if (trimmed.length > 40) throw createError('Assistant name must be 40 characters or fewer.', 422)
  return trimmed
}

const validateWakeWordProfile = (value) => {
  if (typeof value !== 'string' || !supportedWakeWords.includes(value)) {
    throw createError(`Wake-word profile must be one of: ${supportedWakeWords.join(', ')}.`, 422)
  }
  return value
}

const validateBoolean = (value, label) => {
  if (typeof value !== 'boolean') throw createError(`${label} must be true or false.`, 422)
  return value
}

const validateVoiceLanguage = (value) => {
  if (typeof value !== 'string') throw createError('Voice language must be a string.', 422)
  const trimmed = value.trim()
  if (trimmed.length < 2 || trimmed.length > 20 || !/^[a-zA-Z]{2,3}(-[a-zA-Z0-9]{2,8})*$/.test(trimmed)) {
    throw createError('Voice language must be a valid language tag such as en or en-US.', 422)
  }
  return trimmed
}

const validateNotificationPreferences = (value) => {
  if (!isPlainObject(value)) throw createError('Notification preferences must be an object.', 422)
  const keys = Object.keys(value)
  const unsupported = keys.filter((key) => !notificationPreferenceKeys.includes(key))
  if (unsupported.length) throw createError(`Unsupported notification preference: ${unsupported.join(', ')}.`, 422)
  const preferences = {}
  for (const key of keys) preferences[key] = validateBoolean(value[key], `Notification preference "${key}"`)
  return preferences
}

const validateAssistantProfileUpdate = (body) => {
  if (!isPlainObject(body)) throw createError('Profile update must be an object.', 422)
  const keys = Object.keys(body)
  if (!keys.length) throw createError('Provide at least one assistant profile field to update.', 422)
  const unknown = keys.filter((key) => !allowedProfileFields.has(key))
  if (unknown.length) throw createError(`Unsupported assistant profile field: ${unknown.join(', ')}.`, 422)

  const fields = {}
  if (body.displayName !== undefined) fields.displayName = validateDisplayName(body.displayName)
  if (body.wakeWordProfile !== undefined) fields.wakeWordProfile = validateWakeWordProfile(body.wakeWordProfile)
  if (body.voiceEnabled !== undefined) fields.voiceEnabled = validateBoolean(body.voiceEnabled, 'voiceEnabled')
  if (body.voiceRepliesEnabled !== undefined) fields.voiceRepliesEnabled = validateBoolean(body.voiceRepliesEnabled, 'voiceRepliesEnabled')
  if (body.voiceLanguage !== undefined) fields.voiceLanguage = validateVoiceLanguage(body.voiceLanguage)
  if (body.notificationPreferences !== undefined) fields.notificationPreferences = validateNotificationPreferences(body.notificationPreferences)
  if (body.onboardingCompleted !== undefined) fields.onboardingCompleted = validateBoolean(body.onboardingCompleted, 'onboardingCompleted')
  return fields
}

module.exports = {
  supportedWakeWords,
  notificationPreferenceKeys,
  defaultNotificationPreferences,
  defaultAssistantProfile,
  validateAssistantProfileUpdate,
}
