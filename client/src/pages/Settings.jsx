import { useAuth } from '../context/useAuth'

function Settings() {
  const { user } = useAuth()
  return <section className="mx-auto max-w-3xl px-5 py-12 sm:px-8 lg:px-10 lg:py-16"><p className="text-sm font-bold uppercase tracking-[0.16em] text-[#6d9180]">Workspace</p><h1 className="mt-2 text-3xl font-bold tracking-tight">Settings</h1><div className="mt-8 rounded-2xl border border-[#dce6de] bg-white p-6 shadow-sm"><h2 className="text-lg font-bold">Profile</h2><p className="mt-1 text-sm text-[#718279]">Your authenticated account information.</p><dl className="mt-6 grid gap-4 sm:grid-cols-2"><div className="rounded-xl bg-[#f4f7f4] p-4"><dt className="text-xs font-bold uppercase tracking-wider text-[#809389]">Name</dt><dd className="mt-1 text-sm font-semibold">{user.name}</dd></div><div className="rounded-xl bg-[#f4f7f4] p-4"><dt className="text-xs font-bold uppercase tracking-wider text-[#809389]">Email</dt><dd className="mt-1 wrap-break-word text-sm font-semibold">{user.email}</dd></div></dl></div></section>
}

export default Settings
