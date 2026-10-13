const mongoose = require('mongoose')

const voiceCommandSchema = new mongoose.Schema({
  userId: { type: mongoose.Schema.Types.ObjectId, ref: 'User', required: true },
  commandId: { type: String, required: true },
  action: { type: String, required: true },
  result: { type: mongoose.Schema.Types.Mixed, required: true },
}, { timestamps: true })

voiceCommandSchema.index({ userId: 1, commandId: 1 }, { unique: true })
voiceCommandSchema.index({ createdAt: 1 }, { expireAfterSeconds: 86400 })

module.exports = mongoose.model('VoiceCommand', voiceCommandSchema)