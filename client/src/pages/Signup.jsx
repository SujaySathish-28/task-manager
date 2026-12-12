import { useState } from 'react'
import { Link, useNavigate } from 'react-router-dom'
import { getCsrfToken, signup as signupRequest } from '../services/authService'

const messageFromError = (error) => error.response?.data?.error?.message || 'Unable to create your account. Please try again.'

function Signup() {
  const navigate = useNavigate()
  const [form, setForm] = useState({ name: '', email: '', password: '', confirmPassword: '' })
  const [showPassword, setShowPassword] = useState(false)
  const [error, setError] = useState('')
  const [loading, setLoading] = useState(false)

  const submit = async (event) => {
    event.preventDefault()
    setError('')
    if (form.name.trim().length < 2) return setError('Name must be at least 2 characters.')
    if (!/^\S+@\S+\.\S+$/.test(form.email)) return setError('Enter a valid email address.')
    if (form.password.length < 8) return setError('Password must be at least 8 characters.')
    if (form.password !== form.confirmPassword) return setError('Passwords do not match.')
    setLoading(true)
    try {
      await getCsrfToken()
      await signupRequest(form)
      navigate('/login', { replace: true, state: { message: 'Account created. Please sign in.' } })
    } catch (requestError) {
      setError(messageFromError(requestError))
    } finally {
      setLoading(false)
    }
  }

  return <main className="flex min-h-screen items-center justify-center bg-[#f4f7f4] px-5 py-10"><div className="w-full max-w-md"><Link to="/" className="mx-auto flex w-fit items-center gap-3 text-lg font-bold text-[#16251f]"><span className="grid size-9 place-items-center rounded-xl bg-[#175c45] text-sm text-white">T</span>Taskflow</Link><div className="mt-8 rounded-2xl border border-[#dce6de] bg-white p-6 shadow-sm sm:p-8"><p className="text-sm font-bold uppercase tracking-[0.16em] text-[#6d9180]">Get started</p><h1 className="mt-2 text-3xl font-bold">Create your account</h1><p className="mt-3 text-sm text-[#718279]">A focused workspace for meaningful work.</p>{error && <p role="alert" className="mt-5 rounded-xl bg-[#fff0f0] p-3 text-sm font-semibold text-[#a34242]">{error}</p>}<form onSubmit={submit} className="mt-6 space-y-4"><label className="block text-sm font-semibold">Name<input type="text" autoComplete="name" value={form.name} onChange={(event) => setForm({ ...form, name: event.target.value })} className="mt-2 w-full rounded-xl border border-[#cddbd0] px-4 py-3 font-normal outline-none focus:border-[#175c45]" /></label><label className="block text-sm font-semibold">Email<input type="email" autoComplete="email" value={form.email} onChange={(event) => setForm({ ...form, email: event.target.value })} className="mt-2 w-full rounded-xl border border-[#cddbd0] px-4 py-3 font-normal outline-none focus:border-[#175c45]" /></label><label className="block text-sm font-semibold">Password<div className="relative mt-2"><input type={showPassword ? 'text' : 'password'} autoComplete="new-password" value={form.password} onChange={(event) => setForm({ ...form, password: event.target.value })} className="w-full rounded-xl border border-[#cddbd0] px-4 py-3 pr-20 font-normal outline-none focus:border-[#175c45]" /><button type="button" onClick={() => setShowPassword(!showPassword)} className="absolute right-3 top-1/2 -translate-y-1/2 text-xs font-bold text-[#6d9180]">{showPassword ? 'Hide' : 'Show'}</button></div></label><label className="block text-sm font-semibold">Confirm password<input type={showPassword ? 'text' : 'password'} autoComplete="new-password" value={form.confirmPassword} onChange={(event) => setForm({ ...form, confirmPassword: event.target.value })} className="mt-2 w-full rounded-xl border border-[#cddbd0] px-4 py-3 font-normal outline-none focus:border-[#175c45]" /></label><button disabled={loading} className="w-full rounded-xl bg-[#175c45] px-4 py-3 font-bold text-white transition hover:bg-[#124936] disabled:cursor-wait disabled:opacity-60">{loading ? 'Creating account...' : 'Create account'}</button></form><p className="mt-6 text-center text-sm text-[#718279]">Already have an account? <Link to="/login" className="font-bold text-[#175c45]">Sign in</Link></p></div></div></main>
}

export default Signup
