import { useEffect, useState } from 'react'
import { getCsrfToken, getCurrentUser, login as loginRequest, logout as logoutRequest } from '../services/authService'
import { AuthContext } from './authContext'

export function AuthProvider({ children }) {
  const [user, setUser] = useState(null)
  const [loading, setLoading] = useState(true)

  useEffect(() => {
    let active = true
    const hydrateSession = async () => {
      try {
        await getCsrfToken()
        const response = await getCurrentUser()
        if (active) setUser(response.data.data.user)
      } catch {
        if (active) setUser(null)
      } finally {
        if (active) setLoading(false)
      }
    }
    hydrateSession()
    return () => { active = false }
  }, [])

  const login = async (credentials) => {
    await getCsrfToken()
    const response = await loginRequest(credentials)
    setUser(response.data.data.user)
    return response.data
  }

  const logout = async () => {
    try { await logoutRequest() } finally { setUser(null) }
  }

  return <AuthContext.Provider value={{ user, loading, isAuthenticated: Boolean(user), login, logout }}>{children}</AuthContext.Provider>
}
