import { synthesizeSpeech } from './voiceService'

const VOICE_LANG_PREFIX = { en: 'en', hi: 'hi', kn: 'kn', te: 'te', mr: 'mr', ta: 'ta' }

let activeAudio = null
let activeUrl = null
let activeFinish = null
let activeUtterance = null
let generation = 0

const pickVoice = (language) => {
  if (typeof window === 'undefined' || !window.speechSynthesis?.getVoices) return null
  const voices = window.speechSynthesis.getVoices()
  if (!voices.length) return null
  const prefix = (VOICE_LANG_PREFIX[(language || 'en').slice(0, 2).toLowerCase()] || 'en')
  return voices.find((voice) => voice.lang?.toLowerCase().replace('_', '-').startsWith(prefix))
    || voices.find((voice) => voice.default)
    || voices[0]
}

const detachUtterance = (utterance) => {
  if (!utterance) return
  utterance.onend = null
  utterance.onerror = null
  utterance.onstart = null
}

const releaseAudio = (result = 'canceled') => {
  const finish = activeFinish
  activeFinish = null
  if (activeAudio) {
    activeAudio.onended = null
    activeAudio.onerror = null
    try { activeAudio.pause() } catch { /* The element may already be detached. */ }
    activeAudio = null
  }
  if (activeUrl) {
    URL.revokeObjectURL(activeUrl)
    activeUrl = null
  }
  finish?.(result)
}

export const stopSpeaking = () => {
  generation += 1
  releaseAudio('canceled')
  if (activeUtterance) {
    detachUtterance(activeUtterance)
    activeUtterance = null
  }
  window.speechSynthesis?.cancel()
}

export const speak = (message, language = 'en', onDone) => {
  if (typeof window === 'undefined' || !window.speechSynthesis || typeof SpeechSynthesisUtterance === 'undefined') return false
  stopSpeaking()
  const token = generation
  const utterance = new SpeechSynthesisUtterance(message)
  activeUtterance = utterance
  let completed = false
  const finish = () => {
    if (completed) return
    completed = true
    if (activeUtterance === utterance) activeUtterance = null
    detachUtterance(utterance)
    if (token === generation) onDone?.()
  }
  const voice = pickVoice(language)
  if (voice) {
    utterance.voice = voice
    utterance.lang = voice.lang
  } else {
    utterance.lang = language
  }
  utterance.rate = 1
  utterance.pitch = 1
  utterance.onend = finish
  utterance.onerror = finish
  window.speechSynthesis.speak(utterance)
  return true
}

export const speakRemote = async (message, language = 'en', onDone) => {
  if (typeof window === 'undefined' || typeof Audio === 'undefined') return 'failed'
  const token = ++generation
  releaseAudio('canceled')
  if (activeUtterance) {
    detachUtterance(activeUtterance)
    activeUtterance = null
  }
  window.speechSynthesis?.cancel()

  let response
  try {
    response = await synthesizeSpeech(message, language)
  } catch {
    return token === generation ? 'failed' : 'canceled'
  }
  if (token !== generation) return 'canceled'

  const blob = response.data instanceof Blob
    ? response.data
    : new Blob([response.data], { type: response.headers?.['content-type'] || 'audio/mpeg' })
  if (!blob.size) return 'failed'

  const url = URL.createObjectURL(blob)
  const audio = new Audio(url)
  activeUrl = url
  activeAudio = audio

  return new Promise((resolve) => {
    let finished = false
    const finish = (result) => {
      if (finished) return
      finished = true
      if (activeFinish === finish) activeFinish = null
      audio.onended = null
      audio.onerror = null
      if (activeAudio === audio) activeAudio = null
      if (activeUrl === url) activeUrl = null
      URL.revokeObjectURL(url)
      if (result === 'played' && token === generation) onDone?.()
      resolve(result)
    }
    activeFinish = finish
    audio.onended = () => finish('played')
    audio.onerror = () => finish('failed')
    audio.play().catch(() => finish('failed'))
  })
}

export const speechSynthesisSupported = () => typeof window !== 'undefined' && 'speechSynthesis' in window
