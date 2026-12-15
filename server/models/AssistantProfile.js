const mongoose = require('mongoose')
const { supportedWakeWords } = require('../utilities/assistantValidation')

const notificationPreferencesSchema = new mongoose.Schema({
  taskReminders: { type: Boolean, default: true },
  alarms: { type: Boolean, default: true },
  todoNudges: { type: Boolean, default: false },
  dailySummary: { type: Boolean, default: false },
}, { _id: false })

const assistantProfileSchema = new mongoose.Schema({
  userId: { type: mongoose.Schema.Types.ObjectId, ref: 'User', required: true, unique: true, index: true },
  displayName: { type: String, trim: true, minlength: 2, maxlength: 40, default: 'Magnus' },
  wakeWordProfile: { type: String, enum: supportedWakeWords, default: 'jarvis' },
  voiceEnabled: { type: Boolean, default: true },
  voiceRepliesEnabled: { type: Boolean, default: true },
  voiceLanguage: { type: String, trim: true, maxlength: 20, default: 'en' },
  notificationPreferences: { type: notificationPreferencesSchema, default: () => ({}) },
  onboardingCompleted: { type: Boolean, default: false },
}, { timestamps: true })

module.exports = mongoose.model('AssistantProfile', assistantProfileSchema)
