const mongoose = require('mongoose')

const taskSchema = new mongoose.Schema({
  userId: { type: mongoose.Schema.Types.ObjectId, ref: 'User', required: true, index: true },
  title: { type: String, required: true, trim: true, minlength: 1, maxlength: 160 },
  description: { type: String, trim: true, maxlength: 2000, default: '' },
  dueDateTime: { type: Date, default: null },
  priority: { type: String, enum: ['Low', 'Medium', 'High'], default: 'Medium' },
  status: { type: String, enum: ['Pending', 'In Progress', 'Completed'], default: 'Pending' },
}, { timestamps: true })

taskSchema.index({ userId: 1, status: 1, dueDateTime: 1 })
taskSchema.index({ userId: 1, priority: 1, createdAt: -1 })

module.exports = mongoose.model('Task', taskSchema)