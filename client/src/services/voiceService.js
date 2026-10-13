import axios from 'axios'

const voiceApi = axios.create({ baseURL: import.meta.env.VITE_VOICE_API_URL || 'http://localhost:8000', withCredentials: true })

voiceApi.interceptors.request.use((config) => {
	const csrfCookie = document.cookie.split('; ').find((cookie) => cookie.startsWith('tm_csrf='))
	if (csrfCookie && !['get', 'head', 'options'].includes(config.method?.toLowerCase())) config.headers['X-CSRF-Token'] = decodeURIComponent(csrfCookie.split('=')[1])
	return config
})

export const interpretVoiceCommand = (payload) => voiceApi.post('/voice/command', payload)
export const interpretVoiceAudio = (blob, fields = {}) => {
	const form = new FormData()
	form.append('file', blob, 'voice-command.webm')
	Object.entries(fields).forEach(([key, value]) => { if (value !== undefined && value !== null) form.append(key, typeof value === 'object' ? JSON.stringify(value) : String(value)) })
	return voiceApi.post('/voice/command', form)
}