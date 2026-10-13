import axios from 'axios'

const apiHost = window.location.hostname || 'localhost'
const api = axios.create({ baseURL: import.meta.env.VITE_API_URL || `http://${apiHost}:5000/api`, withCredentials: true, headers: { 'Content-Type': 'application/json' } })

api.interceptors.request.use((config) => {
	const csrfCookie = document.cookie.split('; ').find((cookie) => cookie.startsWith('tm_csrf='))
	if (csrfCookie && !['get', 'head', 'options'].includes(config.method?.toLowerCase())) config.headers['X-CSRF-Token'] = decodeURIComponent(csrfCookie.split('=')[1])
	return config
})

export default api