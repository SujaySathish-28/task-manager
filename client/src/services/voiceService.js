import axios from 'axios'

const voiceApi = axios.create({ baseURL: import.meta.env.VITE_VOICE_API_URL || '/voice-service', withCredentials: true })

voiceApi.interceptors.request.use((config) => {
	const csrfCookie = document.cookie.split('; ').find((cookie) => cookie.startsWith('tm_csrf='))
	if (csrfCookie && !['get', 'head', 'options'].includes(config.method?.toLowerCase())) config.headers['X-CSRF-Token'] = decodeURIComponent(csrfCookie.split('=')[1])
	return config
})

export const interpretVoiceCommand = (payload) => voiceApi.post('/voice/command', payload)
export const chatWithAssistant = (payload) => voiceApi.post('/voice/chat', payload, { timeout: 45000 })
export const chatWithAssistantAudio = (blob, fields = {}) => {
	const form = new FormData()
	const extension = blob.type?.includes('wav') ? 'wav' : 'webm'
	form.append('file', blob, `voice-message.${extension}`)
	Object.entries(fields).forEach(([key, value]) => { if (value !== undefined && value !== null) form.append(key, typeof value === 'object' ? JSON.stringify(value) : String(value)) })
	return voiceApi.post('/voice/chat', form, { timeout: 60000 })
}
export const confirmAssistantAction = (id) => voiceApi.post('/voice/chat/confirm', { id })
export const getVoiceServiceHealth = () => voiceApi.get('/health')
export const synthesizeSpeech = (text, language) => voiceApi.post('/voice/speak', { text, language }, { responseType: 'blob', timeout: 20000 })
export const transcribeVoiceAudio = (blob) => {
	const form = new FormData()
	form.append('file', blob, 'voice-command.webm')
	return voiceApi.post('/voice/transcribe', form)
}
export const interpretVoiceAudio = (blob, fields = {}) => {
	const form = new FormData()
	form.append('file', blob, 'voice-command.webm')
	Object.entries(fields).forEach(([key, value]) => { if (value !== undefined && value !== null) form.append(key, typeof value === 'object' ? JSON.stringify(value) : String(value)) })
	return voiceApi.post('/voice/command', form)
}