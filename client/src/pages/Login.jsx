import { useState } from 'react'
import { Link, useLocation, useNavigate } from 'react-router-dom'
import { useAuth } from '../context/useAuth'

const messageFromError = (error) => error.response?.data?.error?.message || 'Unable to log in. Please try again.'

function Login() {
  const { login } = useAuth()
  const navigate = useNavigate()
  const location = useLocation()
  const [form, setForm] = useState({ email: '', password: '' })
  const [showPassword, setShowPassword] = useState(false)
  const [error, setError] = useState('')
  const [loading, setLoading] = useState(false)
  const successMessage = location.state?.message

  const submit = async (event) => {
    event.preventDefault()
    setError('')
    if (!form.email || !form.password) return setError('Email and password are required.')
    setLoading(true)
    try {
      await login(form)
      navigate(location.state?.from?.pathname || '/', { replace: true })
    } catch (requestError) {
      setError(messageFromError(requestError))
    } finally {
      setLoading(false)
    }
  }

  return <main className="flex min-h-screen items-center justify-center bg-[#f4f7f4] px-5 py-10"><div className="w-full max-w-md"><Link to="/" className="mx-auto flex w-fit items-center gap-3 text-lg font-bold text-[#16251f]"><span className="grid size-9 place-items-center rounded-xl bg-[#175c45] text-sm text-white">T</span>Taskflow</Link><div className="mt-8 rounded-2xl border border-[#dce6de] bg-white p-6 shadow-sm sm:p-8"><p className="text-sm font-bold uppercase tracking-[0.16em] text-[#6d9180]">Welcome back</p><h1 className="mt-2 text-3xl font-bold">Sign in to your workspace</h1><p className="mt-3 text-sm text-[#718279]">Your projects are waiting for you.</p>{successMessage && <p className="mt-5 rounded-xl bg-[#e4f1e9] p-3 text-sm font-semibold text-[#175c45]">{successMessage}</p>}{error && <p role="alert" className="mt-5 rounded-xl bg-[#fff0f0] p-3 text-sm font-semibold text-[#a34242]">{error}</p>}<form onSubmit={submit} className="mt-6 space-y-5"><label className="block text-sm font-semibold">Email<input type="email" autoComplete="email" value={form.email} onChange={(event) => setForm({ ...form, email: event.target.value })} className="mt-2 w-full rounded-xl border border-[#cddbd0] px-4 py-3 font-normal outline-none focus:border-[#175c45]" /></label><label className="block text-sm font-semibold">Password<div className="relative mt-2"><input type={showPassword ? 'text' : 'password'} autoComplete="current-password" value={form.password} onChange={(event) => setForm({ ...form, password: event.target.value })} className="w-full rounded-xl border border-[#cddbd0] px-4 py-3 pr-20 font-normal outline-none focus:border-[#175c45]" /><button type="button" onClick={() => setShowPassword(!showPassword)} className="absolute right-3 top-1/2 -translate-y-1/2 text-xs font-bold text-[#6d9180]">{showPassword ? 'Hide' : 'Show'}</button></div></label><button disabled={loading} className="w-full rounded-xl bg-[#175c45] px-4 py-3 font-bold text-white transition hover:bg-[#124936] disabled:cursor-wait disabled:opacity-60">{loading ? 'Signing in...' : 'Sign in'}</button></form><p className="mt-6 text-center text-sm text-[#718279]">New to Taskflow? <Link to="/signup" className="font-bold text-[#175c45]">Create an account</Link></p></div></div></main>
}

export default Login
