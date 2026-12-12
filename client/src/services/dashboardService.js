import api from './api'

export const getDashboardSummary = (timezone) => api.get('/dashboard', { params: timezone ? { timezone } : {} })