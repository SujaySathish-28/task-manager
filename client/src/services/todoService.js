import api from './api'

export const listTodoLists = () => api.get('/todolists')
export const createTodoList = (payload) => api.post('/todolists', payload)
export const getTodoList = (id) => api.get(`/todolists/${id}`)
export const updateTodoList = (id, payload) => api.patch(`/todolists/${id}`, payload)
export const deleteTodoList = (id) => api.delete(`/todolists/${id}`)
export const createTodoItem = (listId, payload) => api.post(`/todolists/${listId}/items`, payload)
export const updateTodoItem = (listId, itemId, payload) => api.patch(`/todolists/${listId}/items/${itemId}`, payload)
export const deleteTodoItem = (listId, itemId) => api.delete(`/todolists/${listId}/items/${itemId}`)