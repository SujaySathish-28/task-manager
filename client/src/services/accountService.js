import api from './api'

export const updateProfileName = (name) => api.patch('/account/profile', { name })
export const updateEmail = (payload) => api.patch('/account/email', payload)
export const updatePassword = (payload) => api.patch('/account/password', payload)
export const deleteAccount = (payload) => api.delete('/account', { data: payload })