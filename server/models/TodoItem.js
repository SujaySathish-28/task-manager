const mongoose = require('mongoose')

const todoItemSchema = new mongoose.Schema({
  userId: { type: mongoose.Schema.Types.ObjectId, ref: 'User', required: true, index: true },
  listId: { type: mongoose.Schema.Types.ObjectId, ref: 'TodoList', required: true, index: true },
  title: { type: String, required: true, trim: true, minlength: 1, maxlength: 200 },
  isCompleted: { type: Boolean, default: false },
}, { timestamps: true })

todoItemSchema.index({ userId: 1, listId: 1, createdAt: 1 })

module.exports = mongoose.model('TodoItem', todoItemSchema)