const Task = require('../models/Task')
const TodoItem = require('../models/TodoItem')
const TodoList = require('../models/TodoList')
const { sendSuccess } = require('../utilities/response')
const { localDayRange } = require('../utilities/timezone')

const getDashboardSummary = async (req, res, next) => {
  try {
    const userId = req.user._id
    const now = new Date()
    const { start: todayStart, end: tomorrow } = localDayRange(req.query.timezone, now)
    const taskQuery = { userId }
    const [taskCounts, todayTasks, upcomingTasks, recentTasks, lists, todoCounts] = await Promise.all([
      Task.aggregate([{ $match: taskQuery }, { $group: { _id: '$status', count: { $sum: 1 } } }]),
      Task.find({ ...taskQuery, dueDateTime: { $gte: todayStart, $lt: tomorrow } }).sort({ dueDateTime: 1 }).limit(10),
      Task.find({ ...taskQuery, dueDateTime: { $gte: now }, status: { $ne: 'Completed' } }).sort({ dueDateTime: 1 }).limit(5),
      Task.find(taskQuery).sort({ createdAt: -1 }).limit(5),
      TodoList.find(taskQuery).sort({ createdAt: -1 }),
      TodoItem.aggregate([{ $match: { userId } }, { $group: { _id: '$listId', total: { $sum: 1 }, completed: { $sum: { $cond: ['$isCompleted', 1, 0] } } } }]),
    ])
    const counts = Object.fromEntries(taskCounts.map((item) => [item._id, item.count]))
    const todoMap = new Map(todoCounts.map((item) => [String(item._id), item]))
    const publicTask = (task) => task.toObject()
    sendSuccess(res, 200, {
      tasks: { total: taskCounts.reduce((sum, item) => sum + item.count, 0), pending: counts.Pending || 0, inProgress: counts['In Progress'] || 0, completed: counts.Completed || 0 },
      today: todayTasks.map(publicTask),
      upcoming: upcomingTasks.map(publicTask),
      recent: recentTasks.map(publicTask),
      todoLists: lists.map((list) => { const count = todoMap.get(String(list._id)); return { ...list.toObject(), progress: count ? { completed: count.completed, total: count.total } : { completed: 0, total: 0 } } }),
    })
  } catch (error) { next(error) }
}

module.exports = { getDashboardSummary }