import { Link } from 'react-router-dom'

function TodoListCard({ list, onRename, onDelete }) {
  const total = list.progress?.total || 0
  const completed = list.progress?.completed || 0
  const percent = total ? Math.round((completed / total) * 100) : 0
  return <article className="rounded-2xl border border-[#dce6de] bg-white p-5 shadow-sm"><div className="flex items-start justify-between gap-4"><div className="min-w-0"><h2 className="break-words text-lg font-bold">{list.name}</h2><p className="mt-1 text-sm text-[#809389]">{completed} of {total} completed</p></div><span className="shrink-0 rounded-full bg-[#e4f1e9] px-2.5 py-1 text-xs font-bold text-[#175c45]">{percent}%</span></div><div className="mt-5 h-2 overflow-hidden rounded-full bg-[#edf2ee]"><div className="h-full rounded-full bg-[#5eaa7b] transition-all" style={{ width: `${percent}%` }} /></div><div className="mt-5 flex items-center justify-between gap-3"><Link to={`/todo-lists/${list._id}`} className="text-sm font-bold text-[#175c45] hover:underline">Open list -&gt;</Link><div className="flex gap-3 text-xs font-bold text-[#809389]"><button type="button" onClick={() => onRename(list)} className="hover:text-[#175c45]">Rename</button><button type="button" onClick={() => onDelete(list)} className="hover:text-[#a34242]">Delete</button></div></div></article>
}

export default TodoListCard