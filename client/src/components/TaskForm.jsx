import { useState } from 'react'
import { localDateTimeToIso, toDateTimeLocal } from '../utilities/date'

const emptyTask = { title: '', description: '', dueDateTime: '', priority: 'Medium', status: 'Pending' }

function TaskForm({ task, onSubmit, onCancel, loading }) {
  const [form, setForm] = useState(() => task ? { title: task.title, description: task.description || '', dueDateTime: toDateTimeLocal(task.dueDateTime), priority: task.priority, status: task.status } : emptyTask)
  const [error, setError] = useState('')

  const update = (field, value) => setForm((current) => ({ ...current, [field]: value }))
  const submit = async (event) => {
    event.preventDefault()
    if (!form.title.trim()) return setError('Add a title before saving.')
    setError('')
    await onSubmit({ ...form, title: form.title.trim(), dueDateTime: localDateTimeToIso(form.dueDateTime) })
    if (!task) setForm(emptyTask)
  }

  return <form onSubmit={submit} className="rounded-2xl border border-[#dce6de] bg-white p-5 shadow-sm sm:p-6"><div className="flex items-center justify-between"><h2 className="text-xl font-bold">{task ? 'Edit task' : 'Add a task'}</h2>{task && <button type="button" onClick={onCancel} className="text-sm font-bold text-[#718279]">Cancel</button>}</div>{error && <p role="alert" className="mt-4 rounded-xl bg-[#fff0f0] p-3 text-sm font-semibold text-[#a34242]">{error}</p>}<div className="mt-5 space-y-4"><label className="block text-sm font-semibold">Title<input autoFocus={!task} value={form.title} maxLength="160" onChange={(event) => update('title', event.target.value)} className="mt-2 w-full rounded-xl border border-[#cddbd0] px-4 py-3 font-normal outline-none focus:border-[#175c45]" placeholder="What needs to get done?" /></label><label className="block text-sm font-semibold">Description<textarea value={form.description} maxLength="2000" onChange={(event) => update('description', event.target.value)} className="mt-2 min-h-24 w-full resize-y rounded-xl border border-[#cddbd0] px-4 py-3 font-normal outline-none focus:border-[#175c45]" placeholder="Add useful context" /></label><div className="grid gap-4 sm:grid-cols-3"><label className="block text-sm font-semibold">Due date and time<input type="datetime-local" value={form.dueDateTime} onChange={(event) => update('dueDateTime', event.target.value)} className="mt-2 w-full rounded-xl border border-[#cddbd0] px-3 py-3 text-sm font-normal outline-none focus:border-[#175c45]" /></label><label className="block text-sm font-semibold">Priority<select value={form.priority} onChange={(event) => update('priority', event.target.value)} className="mt-2 w-full rounded-xl border border-[#cddbd0] bg-white px-3 py-3 text-sm font-normal outline-none focus:border-[#175c45]"><option>Low</option><option>Medium</option><option>High</option></select></label><label className="block text-sm font-semibold">Status<select value={form.status} onChange={(event) => update('status', event.target.value)} className="mt-2 w-full rounded-xl border border-[#cddbd0] bg-white px-3 py-3 text-sm font-normal outline-none focus:border-[#175c45]"><option>Pending</option><option>In Progress</option><option>Completed</option></select></label></div><button disabled={loading} className="w-full rounded-xl bg-[#175c45] px-4 py-3 font-bold text-white transition hover:bg-[#124936] disabled:cursor-wait disabled:opacity-60">{loading ? 'Saving...' : task ? 'Save changes' : 'Add task'}</button></div></form>
}

export default TaskForm