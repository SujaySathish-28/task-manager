const AssistantProfile = require('../models/AssistantProfile')
const {
  supportedWakeWords,
  defaultNotificationPreferences,
} = require('../utilities/assistantValidation')

const upsertOptions = { upsert: true, returnDocument: 'after', runValidators: true, setDefaultsOnInsert: true }

const handleDuplicateInsert = async (error, userId) => {
  if (error?.code !== 11000) throw error
  const existing = await AssistantProfile.findOne({ userId })
  if (!existing) throw error
  return existing
}

const getProfile = async (userId) => {
  try {
    return await AssistantProfile.findOneAndUpdate({ userId }, { $setOnInsert: { userId } }, upsertOptions)
  } catch (error) {
    return handleDuplicateInsert(error, userId)
  }
}

const updateProfile = async (userId, fields) => {
  const update = { ...fields }
  if (fields.notificationPreferences) {
    delete update.notificationPreferences
    for (const [key, value] of Object.entries(fields.notificationPreferences)) {
      update[`notificationPreferences.${key}`] = value
    }
  }
  try {
    return await AssistantProfile.findOneAndUpdate({ userId }, { $set: update, $setOnInsert: { userId } }, upsertOptions)
  } catch (error) {
    return handleDuplicateInsert(error, userId)
  }
}

const publicProfile = (profile) => {
  const preferences = profile.notificationPreferences?.toObject
    ? profile.notificationPreferences.toObject()
    : profile.notificationPreferences || {}
  return {
    id: String(profile._id),
    displayName: profile.displayName,
    wakeWordProfile: profile.wakeWordProfile,
    supportedWakeWords: [...supportedWakeWords],
    voiceEnabled: profile.voiceEnabled,
    voiceRepliesEnabled: profile.voiceRepliesEnabled,
    voiceLanguage: profile.voiceLanguage,
    notificationPreferences: { ...defaultNotificationPreferences(), ...preferences },
    onboardingCompleted: profile.onboardingCompleted,
    createdAt: profile.createdAt,
    updatedAt: profile.updatedAt,
  }
}

module.exports = { getProfile, updateProfile, publicProfile }
