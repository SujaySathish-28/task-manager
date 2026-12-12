import { useCallback, useEffect, useState } from 'react'
import ErrorMessage from '../components/ErrorMessage'
import TaskCard from '../components/TaskCard'
import TaskForm from '../components/TaskForm'
import { createTask, deleteTask, listTasks, updateTask } from '../services/taskService'

const errorMessage = (error) => error.response?.data?.error?.message || 'The task request could not be completed.'

function Tasks() {
  const [tasks, setTasks] = useState([])
  const [filters, setFilters] = useState({ search: '', status: '', priority: '', dateFrom: '', dateTo: '' })
  const [editingTask, setEditingTask] = useState(null)
  const [showForm, setShowForm] = useState(false)
  const [loading, setLoading] = useState(true)
  const [saving, setSaving] = useState(false)
  const [actionLoading, setActionLoading] = useState(false)
  const [error, setError] = useState('')
  const [notice, setNotice] = useState('')

  const loadTasks = useCallback(async () => {
    try {
      const response = await listTasks(Object.fromEntries(Object.entries(filters).filter(([, value]) => value)))
      setTasks(response.data.data.tasks)
      setError('')
    } catch (requestError) {
      setError(errorMessage(requestError))
    } finally {
      setLoading(false)
    }
  }, [filters])

  const reloadTasks = useCallback(() => { setLoading(true); setError(''); loadTasks() }, [loadTasks])

  // oxlint-disable-next-line react/set-state-in-effect -- fetching from the API is an external-system sync; state is only set after the await settles.
  useEffect(() => { loadTasks() }, [loadTasks])

  useEffect(() => {
    const refresh = () => { reloadTasks() }
    window.addEventListener('tasks:refresh', refresh)
    return () => window.removeEventListener('tasks:refresh', refresh)
  }, [reloadTasks])

  const saveTask = async (payload) => {
    setSaving(true)
    setError('')
    setNotice('')
    try {
      const response = editingTask ? await updateTask(editingTask._id, payload) : await createTask(payload)
      const savedTask = response.data.data.task
      setTasks((current) => editingTask ? current.map((task) => task._id === savedTask._id ? savedTask : task) : [savedTask, ...current])
      setEditingTask(null)
      setShowForm(false)
      setNotice(response.data.message)
    } catch (requestError) {
      setError(errorMessage(requestError))
    } finally {
      setSaving(false)
    }
  }

  const completeTask = async (task) => {
    setActionLoading(true)
    setError('')
    setNotice('')
    try {
      const response = await updateTask(task._id, { status: 'Completed' })
      const updatedTask = response.data.data.task
      setTasks((current) => current.map((item) => item._id === updatedTask._id ? updatedTask : item))
      setNotice('Task marked complete.')
    } catch (requestError) {
      setError(errorMessage(requestError))
    } finally {
      setActionLoading(false)
    }
  }

  const removeTask = async (task) => {
    if (!window.confirm(`Delete “${task.title}”? This cannot be undone.`)) return
    setActionLoading(true)
    setError('')
    setNotice('')
    try {
      const response = await deleteTask(task._id)
      const deletedTask = response.data.data.task
      setTasks((current) => current.filter((item) => item._id !== deletedTask._id))
      setNotice(response.data.message)
    } catch (requestError) {
      setError(errorMessage(requestError))
    } finally {
      setActionLoading(false)
    }
  }

  const beginEdit = (task) => { setEditingTask(task); setShowForm(true); window.scrollTo({ top: 0, behavior: 'smooth' }) }
  const changeFilter = (field, value) => { setLoading(true); setFilters((current) => ({ ...current, [field]: value })) }

  return <section className="mx-auto max-w-7xl px-5 py-8 sm:px-8 lg:px-10 lg:py-12"><div className="flex flex-col justify-between gap-5 sm:flex-row sm:items-end"><div><p className="text-sm font-bold uppercase tracking-[0.16em] text-[#6d9180]">Workspace</p><h1 className="mt-2 text-3xl font-bold tracking-tight sm:text-4xl">My tasks</h1><p className="mt-3 text-[#718279]">Keep the important work visible and moving.</p></div><button type="button" onClick={() => { setEditingTask(null); setShowForm(true) }} className="inline-flex w-fit items-center rounded-xl bg-[#175c45] px-4 py-3 text-sm font-bold text-white shadow-sm transition hover:bg-[#124936]">+ Add task</button></div>{notice && <p role="status" className="mt-6 rounded-xl bg-[#e4f1e9] p-3 text-sm font-semibold text-[#175c45]">{notice}</p>}{error && <div className="mt-6"><ErrorMessage message={error} /></div>}<div className="mt-8 grid gap-6 lg:grid-cols-[minmax(280px,360px)_1fr]">{showForm && <TaskForm key={editingTask?._id || 'new'} task={editingTask} onSubmit={saveTask} onCancel={() => { setEditingTask(null); setShowForm(false) }} loading={saving} />}<div className={showForm ? '' : 'lg:col-span-2'}><div className="rounded-2xl border border-[#dce6de] bg-white p-4"><div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-5"><input aria-label="Search tasks" value={filters.search} onChange={(event) => changeFilter('search', event.target.value)} placeholder="Search tasks" className="rounded-xl border border-[#cddbd0] px-3 py-2.5 text-sm outline-none focus:border-[#175c45] lg:col-span-2" /><select aria-label="Filter by status" value={filters.status} onChange={(event) => changeFilter('status', event.target.value)} className="rounded-xl border border-[#cddbd0] bg-white px-3 py-2.5 text-sm outline-none focus:border-[#175c45]"><option value="">All statuses</option><option>Pending</option><option>In Progress</option><option>Completed</option></select><select aria-label="Filter by priority" value={filters.priority} onChange={(event) => changeFilter('priority', event.target.value)} className="rounded-xl border border-[#cddbd0] bg-white px-3 py-2.5 text-sm outline-none focus:border-[#175c45]"><option value="">All priorities</option><option>Low</option><option>Medium</option><option>High</option></select><button type="button" onClick={() => setFilters({ search: '', status: '', priority: '', dateFrom: '', dateTo: '' })} className="rounded-xl border border-[#cddbd0] px-3 py-2.5 text-sm font-bold text-[#64756b]">Clear filters</button></div><div className="mt-3 grid gap-3 sm:grid-cols-2"><label className="text-xs font-bold text-[#718279]">From<input aria-label="Filter from date" type="date" value={filters.dateFrom} onChange={(event) => changeFilter('dateFrom', event.target.value)} className="mt-1 w-full rounded-xl border border-[#cddbd0] px-3 py-2 text-sm font-normal text-[#16251f]" /></label><label className="text-xs font-bold text-[#718279]">To<input aria-label="Filter to date" type="date" value={filters.dateTo} onChange={(event) => changeFilter('dateTo', event.target.value)} className="mt-1 w-full rounded-xl border border-[#cddbd0] px-3 py-2 text-sm font-normal text-[#16251f]" /></label></div></div>{loading ? <div className="mt-5 rounded-2xl border border-[#dce6de] bg-white p-10 text-center text-sm text-[#718279]">Loading tasks...</div> : tasks.length === 0 ? <div className="mt-5 rounded-2xl border border-dashed border-[#bfd0c3] bg-white p-10 text-center"><h2 className="text-xl font-bold">No tasks found</h2><p className="mt-2 text-sm text-[#718279]">Create a task or adjust your filters to get started.</p></div> : <div className="mt-5 grid gap-4 xl:grid-cols-2">{tasks.map((task) => <TaskCard key={task._id} task={task} onEdit={beginEdit} onComplete={completeTask} onDelete={removeTask} actionLoading={actionLoading} />)}</div>}</div></div></section>
}

export default Tasks
