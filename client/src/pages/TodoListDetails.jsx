import { useCallback, useEffect, useRef, useState } from 'react'
import { Link, useParams } from 'react-router-dom'
import ErrorMessage from '../components/ErrorMessage'
import TodoForm from '../components/TodoForm'
import TodoItem from '../components/TodoItem'
import { createTodoItem, deleteTodoItem, getTodoList, updateTodoItem } from '../services/todoService'

const errorMessage = (error) => error.response?.data?.error?.message || 'The To-Do request could not be completed.'

function TodoListDetails() {
  const { id } = useParams(); const requestVersion = useRef(0); const [data, setData] = useState(null); const [loading, setLoading] = useState(true); const [saving, setSaving] = useState(false); const [editing, setEditing] = useState(null); const [error, setError] = useState(''); const [notice, setNotice] = useState('')
  const load = useCallback(async () => { const version = ++requestVersion.current; try { const response = await getTodoList(id); if (version === requestVersion.current) { setData(response.data.data); setError('') } } catch (requestError) { if (version === requestVersion.current) setError(errorMessage(requestError)) } finally { if (version === requestVersion.current) setLoading(false) } }, [id])
  // oxlint-disable-next-line react/set-state-in-effect -- fetching from the API is an external-system sync; state is only set after the await settles.
  useEffect(() => { load() }, [load])
  const refresh = async (message) => { const version = ++requestVersion.current; const response = await getTodoList(id); if (version === requestVersion.current) { setData(response.data.data); setNotice(message) } }
  const saveItem = async ({ title }) => { setSaving(true); setError(''); try { const response = editing ? await updateTodoItem(id, editing._id, { title }) : await createTodoItem(id, { title }); await refresh(response.data.message); setEditing(null) } catch (requestError) { setError(errorMessage(requestError)) } finally { setSaving(false) } }
  const toggle = async (item) => { setSaving(true); setError(''); try { const response = await updateTodoItem(id, item._id, { isCompleted: !item.isCompleted }); await refresh(response.data.message) } catch (requestError) { setError(errorMessage(requestError)) } finally { setSaving(false) } }
  const remove = async (item) => { if (!window.confirm(`Delete “${item.title}”? This cannot be undone.`)) return; try { const response = await deleteTodoItem(id, item._id); await refresh(response.data.message) } catch (requestError) { setError(errorMessage(requestError)) } }
  if (loading) return <section className="mx-auto max-w-3xl px-5 py-12 text-center text-sm text-[#718279]">Loading list...</section>
  if (!data) return <section className="mx-auto max-w-3xl px-5 py-12"><ErrorMessage message={error || 'List not found.'} /></section>
  return <section className="mx-auto max-w-3xl px-5 py-8 sm:px-8 lg:py-12"><Link to="/todo-lists" className="text-sm font-bold text-[#175c45]">&lt;- All lists</Link><div className="mt-6 flex flex-col justify-between gap-4 sm:flex-row sm:items-end"><div><p className="text-sm font-bold uppercase tracking-[0.16em] text-[#6d9180]">Checklist</p><h1 className="mt-2 text-3xl font-bold tracking-tight">{data.list.name}</h1><p className="mt-2 text-sm text-[#718279]">{data.progress.completed} of {data.progress.total} items completed</p></div><span className="rounded-full bg-[#e4f1e9] px-3 py-1 text-sm font-bold text-[#175c45]">{data.progress.total ? Math.round((data.progress.completed / data.progress.total) * 100) : 0}% complete</span></div>{notice && <p role="status" className="mt-6 rounded-xl bg-[#e4f1e9] p-3 text-sm font-semibold text-[#175c45]">{notice}</p>}{error && <div className="mt-6"><ErrorMessage message={error} /></div>}<div className="mt-8"><TodoForm key={editing?._id || 'new'} initialTitle={editing?.title || ''} onSubmit={saveItem} onCancel={editing ? () => setEditing(null) : undefined} loading={saving} itemMode /> </div><div className="mt-6 rounded-2xl border border-[#dce6de] bg-white px-5">{data.items.length ? <ul>{data.items.map((item) => <TodoItem key={item._id} item={item} onToggle={toggle} onEdit={setEditing} onDelete={remove} actionLoading={saving} />)}</ul> : <div className="py-12 text-center"><h2 className="text-lg font-bold">This list is empty</h2><p className="mt-2 text-sm text-[#718279]">Add your first checklist item above.</p></div>}</div></section>
}

export default TodoListDetails