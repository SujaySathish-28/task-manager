import axios from 'axios'

export const AUTH_EXPIRED_EVENT = 'auth:expired'

const apiHost = window.location.hostname || 'localhost'
const api = axios.create({ baseURL: import.meta.env.VITE_API_URL || `http://${apiHost}:5000/api`, withCredentials: true, timeout: 20000, headers: { 'Content-Type': 'application/json' } })

api.interceptors.request.use((config) => {
	const csrfCookie = document.cookie.split('; ').find((cookie) => cookie.startsWith('tm_csrf='))
	if (csrfCookie && !['get', 'head', 'options'].includes(config.method?.toLowerCase())) config.headers['X-CSRF-Token'] = decodeURIComponent(csrfCookie.split('=')[1])
	return config
})

let csrfRefresh = null

const refreshCsrf = () => {
	if (!csrfRefresh) {
		csrfRefresh = api.get('/auth/csrf', { _skipAuthExpired: true }).finally(() => { csrfRefresh = null })
	}
	return csrfRefresh
}

api.interceptors.response.use((response) => response, async (error) => {
	const { response, config } = error
	if (!response || !config) return Promise.reject(error)
	const status = response.status
	if (status === 401 && !config._skipAuthExpired && typeof window !== 'undefined') {
		window.dispatchEvent(new Event(AUTH_EXPIRED_EVENT))
	}
	const method = config.method?.toLowerCase()
	const csrfFailure = status === 403 && response.data?.error?.message?.toLowerCase().includes('csrf')
	if (csrfFailure && !config._csrfRetried && !['get', 'head', 'options'].includes(method)) {
		config._csrfRetried = true
		try {
			await refreshCsrf()
			return api(config)
		} catch {
			return Promise.reject(error)
		}
	}
	return Promise.reject(error)
})

export default api
