import { useEffect, useRef, useState } from 'react'
import { AUTH_EXPIRED_EVENT } from '../services/api'
import { getCsrfToken, getCurrentUser, login as loginRequest, logout as logoutRequest } from '../services/authService'
import { AuthContext } from './authContextDefinition'

export function AuthProvider({ children }) {
  const [user, setUser] = useState(null)
  const [loading, setLoading] = useState(true)
  const authVersion = useRef(0)

  useEffect(() => {
    let active = true
    const version = authVersion.current
    const hydrateSession = async () => {
      try {
        await getCsrfToken()
        const response = await getCurrentUser()
        if (active && authVersion.current === version) setUser(response.data.data.user)
      } catch {
        if (active && authVersion.current === version) setUser(null)
      } finally {
        if (active) setLoading(false)
      }
    }
    hydrateSession()
    return () => { active = false }
  }, [])

  useEffect(() => {
    const expire = () => {
      authVersion.current += 1
      setUser(null)
      setLoading(false)
    }
    window.addEventListener(AUTH_EXPIRED_EVENT, expire)
    return () => window.removeEventListener(AUTH_EXPIRED_EVENT, expire)
  }, [])

  const login = async (credentials) => {
    authVersion.current += 1
    await getCsrfToken()
    const response = await loginRequest(credentials)
    setUser(response.data.data.user)
    return response.data
  }

  const logout = async () => {
    authVersion.current += 1
    try {
      await logoutRequest()
    } catch {
      // Clear the local session even if the request fails; the API interceptor retries CSRF once.
    } finally {
      setUser(null)
    }
  }

  const updateUser = (nextUser) => setUser(nextUser)

  return <AuthContext.Provider value={{ user, loading, isAuthenticated: Boolean(user), login, logout, updateUser }}>{children}</AuthContext.Provider>
}
