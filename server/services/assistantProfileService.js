const AssistantProfile = require('../models/AssistantProfile')
const {
  supportedWakeWords,
  defaultAssistantProfile,
  defaultNotificationPreferences,
} = require('../utilities/assistantValidation')

const upsertOptions = { upsert: true, returnDocument: 'after', runValidators: true, setDefaultsOnInsert: true }

const handleDuplicateInsert = async (error, userId) => {
  if (error?.code !== 11000) throw error
  const existing = await AssistantProfile.findOne({ userId })
  if (!existing) throw error
  return existing
}

// Older profiles may still store a wake word that is no longer bundled with the
// app (for example "magnus"). Migrate those documents to the Jarvis model so
// the mobile app has a matching offline model.
const normalizeWakeWord = async (profile) => {
  const fallback = defaultAssistantProfile().wakeWordProfile
  if (!profile) return profile
  if (supportedWakeWords.includes(profile.wakeWordProfile)) return profile
  try {
    const migrated = await AssistantProfile.findOneAndUpdate(
      { _id: profile._id },
      { $set: { wakeWordProfile: fallback } },
      { returnDocument: 'after', runValidators: true },
    )
    if (migrated) return migrated
  } catch (_) {
    // Fall back to a normalized response even if the write fails.
  }
  profile.wakeWordProfile = fallback
  return profile
}

const getProfile = async (userId) => {
  let profile
  try {
    profile = await AssistantProfile.findOneAndUpdate({ userId }, { $setOnInsert: { userId } }, upsertOptions)
  } catch (error) {
    profile = await handleDuplicateInsert(error, userId)
  }
  return normalizeWakeWord(profile)
}

const updateProfile = async (userId, fields) => {
  const update = { ...fields }
  if (fields.notificationPreferences) {
    delete update.notificationPreferences
    for (const [key, value] of Object.entries(fields.notificationPreferences)) {
      update[`notificationPreferences.${key}`] = value
    }
  }
  let profile
  try {
    profile = await AssistantProfile.findOneAndUpdate({ userId }, { $set: update, $setOnInsert: { userId } }, upsertOptions)
  } catch (error) {
    profile = await handleDuplicateInsert(error, userId)
  }
  return normalizeWakeWord(profile)
}

const publicProfile = (profile) => {
  const preferences = profile.notificationPreferences?.toObject
    ? profile.notificationPreferences.toObject()
    : profile.notificationPreferences || {}
  return {
    id: String(profile._id),
    displayName: profile.displayName,
    wakeWordProfile: supportedWakeWords.includes(profile.wakeWordProfile)
      ? profile.wakeWordProfile
      : defaultAssistantProfile().wakeWordProfile,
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
