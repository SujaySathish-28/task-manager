const bcrypt = require('bcryptjs')
const User = require('../models/User')
const Session = require('../models/Session')
const Task = require('../models/Task')
const TodoList = require('../models/TodoList')
const TodoItem = require('../models/TodoItem')
const VoiceCommand = require('../models/VoiceCommand')
const AssistantProfile = require('../models/AssistantProfile')

const BCRYPT_ROUNDS = 12

const verifyPassword = async (user, password) => {
  const stored = await User.findById(user._id).select('+passwordHash')
  if (!stored?.passwordHash) return false
  return bcrypt.compare(String(password || ''), stored.passwordHash)
}

const hashPassword = (password) => bcrypt.hash(password, BCRYPT_ROUNDS)

const updateName = (user, name) => User.findByIdAndUpdate(user._id, { $set: { name: String(name).trim() } }, { returnDocument: 'after', runValidators: true })

const updateEmail = (user, email) => User.findByIdAndUpdate(user._id, { $set: { email } }, { returnDocument: 'after', runValidators: true })

const updatePasswordHash = (user, passwordHash) => User.findByIdAndUpdate(user._id, { $set: { passwordHash } })

const revokeOtherSessions = (userId, keepSessionId) => Session.deleteMany({ userId, _id: { $ne: keepSessionId } })

const deleteAccountData = async (userId) => {
  await TodoItem.deleteMany({ userId })
  await TodoList.deleteMany({ userId })
  await Task.deleteMany({ userId })
  await VoiceCommand.deleteMany({ userId })
  await AssistantProfile.deleteMany({ userId })
  await Session.deleteMany({ userId })
  await User.deleteOne({ _id: userId })
}

module.exports = {
  BCRYPT_ROUNDS,
  verifyPassword,
  hashPassword,
  updateName,
  updateEmail,
  updatePasswordHash,
  revokeOtherSessions,
  deleteAccountData,
}