import { useState } from 'react'

function TodoForm({ initialTitle = '', onSubmit, onCancel, loading, itemMode = false }) {
  const [title, setTitle] = useState(initialTitle)
  const [error, setError] = useState('')
  const submit = async (event) => { event.preventDefault(); const value = title.trim(); if (!value) return setError(itemMode ? 'Item title is required.' : 'List name is required.'); setError(''); await onSubmit({ title: value }); if (itemMode && !onCancel) setTitle('') }
  return <form onSubmit={submit} className="rounded-2xl border border-[#dce6de] bg-white p-5 shadow-sm"><label className="block text-sm font-bold">{itemMode ? 'Item title' : 'List name'}<input autoFocus value={title} onChange={(event) => setTitle(event.target.value)} maxLength={itemMode ? 200 : 100} className="mt-2 w-full rounded-xl border border-[#cddbd0] px-4 py-3 font-normal outline-none focus:border-[#175c45]" placeholder={itemMode ? 'Add something to remember' : 'e.g. College Work'} /></label>{error && <p role="alert" className="mt-3 text-sm font-semibold text-[#a34242]">{error}</p>}<div className="mt-4 flex gap-3"><button disabled={loading} className="rounded-xl bg-[#175c45] px-4 py-2.5 text-sm font-bold text-white disabled:opacity-60">{loading ? 'Saving...' : itemMode ? 'Add item' : 'Create list'}</button>{onCancel && <button type="button" onClick={onCancel} className="rounded-xl border border-[#cddbd0] px-4 py-2.5 text-sm font-bold text-[#64756b]">Cancel</button>}</div></form>
}

export default TodoForm