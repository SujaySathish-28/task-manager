const mongoose = require('mongoose')

const todoListSchema = new mongoose.Schema({
  userId: { type: mongoose.Schema.Types.ObjectId, ref: 'User', required: true, index: true },
  name: { type: String, required: true, trim: true, minlength: 1, maxlength: 100 },
}, { timestamps: true })

todoListSchema.index({ userId: 1, createdAt: -1 })

module.exports = mongoose.model('TodoList', todoListSchema)