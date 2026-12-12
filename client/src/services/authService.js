import api from './api'

export const getCsrfToken = () => api.get('/auth/csrf')
export const signup = (payload) => api.post('/auth/signup', payload)
export const login = (payload) => api.post('/auth/login', payload)
export const getCurrentUser = () => api.get('/auth/me')
export const logout = () => api.post('/auth/logout')