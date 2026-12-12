import { synthesizeSpeech } from './voiceService'

const VOICE_LANG_PREFIX = { en: 'en', hi: 'hi', kn: 'kn', te: 'te', mr: 'mr', ta: 'ta' }

let activeAudio = null
let activeUrl = null
let activeFinish = null
let activeRequestFinish = null
let activeUtterance = null
let activeUtteranceFinish = null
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
  const finishUtterance = activeUtteranceFinish
  activeUtteranceFinish = null
  finishUtterance?.()
  const finishRequest = activeRequestFinish
  activeRequestFinish = null
  finishRequest?.('canceled')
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
    if (activeUtteranceFinish === finish) activeUtteranceFinish = null
    detachUtterance(utterance)
    if (token === generation) onDone?.()
  }
  activeUtteranceFinish = finish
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

export const speakRemote = (message, language = 'en', onDone) => {
  if (typeof window === 'undefined' || typeof Audio === 'undefined') return Promise.resolve('failed')
  const token = ++generation
  releaseAudio('canceled')
  const previousRequest = activeRequestFinish
  activeRequestFinish = null
  previousRequest?.('canceled')
  if (activeUtterance) {
    detachUtterance(activeUtterance)
    activeUtterance = null
  }
  window.speechSynthesis?.cancel()

  return new Promise((resolve) => {
    let finished = false
    let audio = null
    let url = null
    const finish = (result) => {
      if (finished) return
      finished = true
      if (activeRequestFinish === finish) activeRequestFinish = null
      if (activeFinish === finish) activeFinish = null
      if (audio) {
        audio.onended = null
        audio.onerror = null
        try { audio.pause() } catch {}
        if (activeAudio === audio) activeAudio = null
        audio = null
      }
      if (url) {
        URL.revokeObjectURL(url)
        if (activeUrl === url) activeUrl = null
        url = null
      }
      if (result === 'played' && token === generation) onDone?.()
      resolve(result)
    }
    activeRequestFinish = finish

    const run = async () => {
      let response
      try {
        response = await synthesizeSpeech(message, language)
      } catch {
        finish(token === generation ? 'failed' : 'canceled')
        return
      }
      if (finished || token !== generation) {
        finish('canceled')
        return
      }

      const blob = response.data instanceof Blob
        ? response.data
        : new Blob([response.data], { type: response.headers?.['content-type'] || 'audio/mpeg' })
      if (!blob.size) {
        finish('failed')
        return
      }

      url = URL.createObjectURL(blob)
      audio = new Audio(url)
      activeUrl = url
      activeAudio = audio
      activeFinish = finish
      audio.onended = () => finish('played')
      audio.onerror = () => finish('failed')
      audio.play().catch(() => finish('failed'))
    }

    run()
  })
}

export const speechSynthesisSupported = () => typeof window !== 'undefined' && 'speechSynthesis' in window
