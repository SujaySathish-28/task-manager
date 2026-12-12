const mongoose = require('mongoose')

const reminderSchema = new mongoose.Schema({
  userId: { type: mongoose.Schema.Types.ObjectId, ref: 'User', required: true, index: true },
  title: { type: String, required: true, trim: true, minlength: 1, maxlength: 160 },
  notes: { type: String, trim: true, maxlength: 1000, default: '' },
  remindAt: { type: Date, required: true },
  taskId: { type: mongoose.Schema.Types.ObjectId, ref: 'Task', default: null },
  completed: { type: Boolean, default: false },
  completedAt: { type: Date, default: null },
  recurrence: {
    type: { type: String, enum: ['none', 'daily', 'weekly', 'monthly'], default: 'none' },
    interval: { type: Number, min: 1, max: 365, default: 1 },
  },
}, { timestamps: true })

reminderSchema.index({ userId: 1, remindAt: 1 })
reminderSchema.index({ userId: 1, completed: 1, remindAt: 1 })
reminderSchema.index({ userId: 1, taskId: 1 })

module.exports = mongoose.model('Reminder', reminderSchema)
