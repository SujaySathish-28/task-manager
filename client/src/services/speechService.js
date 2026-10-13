export const speak = (message) => {
  if (typeof window === 'undefined' || !window.speechSynthesis) return false
  window.speechSynthesis.cancel()
  const utterance = new SpeechSynthesisUtterance(message)
  utterance.rate = 1
  utterance.pitch = 1
  window.speechSynthesis.speak(utterance)
  return true
}

export const speechSynthesisSupported = () => typeof window !== 'undefined' && 'speechSynthesis' in window