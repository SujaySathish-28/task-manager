import { useCallback, useEffect, useRef, useState } from 'react'

const getRecognitionConstructor = () => typeof window !== 'undefined' ? window.SpeechRecognition || window.webkitSpeechRecognition : null

export function useSpeechRecognition({ onFinalTranscript, language = 'en-US' } = {}) {
  const recognitionRef = useRef(null)
  const shouldListenRef = useRef(false)
  const mountedRef = useRef(true)
  const restartTimerRef = useRef(null)
  const startupTimerRef = useRef(null)
  const recognitionStartedRef = useRef(false)
  const callbackRef = useRef(onFinalTranscript)
  const lastFinalRef = useRef('')
  const [supported, setSupported] = useState(Boolean(getRecognitionConstructor()))
  const [listening, setListening] = useState(false)
  const [permission, setPermission] = useState('not-requested')
  const [interimTranscript, setInterimTranscript] = useState('')
  const [finalTranscript, setFinalTranscript] = useState('')
  const [error, setError] = useState('')

  useEffect(() => { callbackRef.current = onFinalTranscript }, [onFinalTranscript])

  const start = useCallback(async () => {
    const Recognition = getRecognitionConstructor()
    if (!Recognition) {
      setSupported(false)
      setPermission('unsupported')
      setError('Live microphone recognition is unavailable in this browser. Use the command box below.')
      return
    }
    if (shouldListenRef.current) return
    try {
      const status = await navigator.permissions?.query({ name: 'microphone' })
      if (status?.state === 'denied') {
        setPermission('denied')
        setError('Microphone access is blocked for this site. Allow it in browser site settings, then try again.')
        return
      }
    } catch { /* Browser permission query support varies. */ }

    shouldListenRef.current = true
    recognitionStartedRef.current = false
    setError('')
    setPermission('requesting')
    setInterimTranscript('')
    lastFinalRef.current = ''

    const createRecognition = () => {
      if (!mountedRef.current || !shouldListenRef.current) return
      const recognition = new Recognition()
      recognition.continuous = true
      recognition.interimResults = true
      recognition.maxAlternatives = 1
      recognition.lang = language
      recognition.onstart = () => {
        if (!mountedRef.current) return
        recognitionStartedRef.current = true
        window.clearTimeout(startupTimerRef.current)
        setPermission('granted')
        setListening(true)
      }
      recognition.onresult = (event) => {
        let interim = ''
        const finals = []
        for (let index = event.resultIndex; index < event.results.length; index += 1) {
          const result = event.results[index]
          const text = result[0]?.transcript?.trim()
          if (!text) continue
          if (result.isFinal) finals.push(text)
          else interim += `${text} `
        }
        if (mountedRef.current) setInterimTranscript(interim.trim())
        for (const text of finals) {
          const normalized = text.toLocaleLowerCase()
          if (normalized === lastFinalRef.current) continue
          lastFinalRef.current = normalized
          if (mountedRef.current) setFinalTranscript((current) => `${current} ${text}`.trim())
          callbackRef.current?.(text)
        }
      }
      recognition.onerror = (event) => {
        if (!mountedRef.current) return
        window.clearTimeout(startupTimerRef.current)
        if (event.error === 'not-allowed' || event.error === 'service-not-allowed') {
          shouldListenRef.current = false
          setPermission('denied')
          setListening(false)
          setError('Microphone permission was denied. Allow microphone access for this site and try again.')
        } else if (event.error === 'network') {
          setError('Speech recognition lost its network connection. Reconnect and press the microphone to resume.')
        } else if (event.error !== 'no-speech' && event.error !== 'aborted') {
          setError(`Speech recognition error: ${event.error}. Use the command box below if needed.`)
        }
      }
      recognition.onend = () => {
        if (!mountedRef.current) return
        window.clearTimeout(startupTimerRef.current)
        setListening(false)
        if (!shouldListenRef.current) return
        window.clearTimeout(restartTimerRef.current)
        restartTimerRef.current = window.setTimeout(() => {
          try { createRecognition() } catch (startError) {
            shouldListenRef.current = false
            setError(startError.message || 'Speech recognition could not restart. Press the microphone to try again.')
          }
        }, 250)
      }
      recognitionRef.current = recognition
      recognition.start()
      window.clearTimeout(startupTimerRef.current)
      startupTimerRef.current = window.setTimeout(() => {
        if (!mountedRef.current || !shouldListenRef.current || recognitionStartedRef.current) return
        shouldListenRef.current = false
        try { recognitionRef.current?.abort() } catch { /* Recognition may be waiting on a native permission prompt. */ }
        recognitionRef.current = null
        setPermission('denied')
        setListening(false)
        setError('Microphone did not start. Allow microphone access in this site’s browser settings, then try again. You can continue by typing below.')
      }, 8000)
    }

    try { createRecognition() } catch (startError) {
      shouldListenRef.current = false
      setPermission('denied')
      setListening(false)
      setError(startError.name === 'NotAllowedError' ? 'Microphone permission was denied. Check this site’s browser permissions.' : startError.message || 'Speech recognition could not start.')
    }
  }, [language])

  const stop = useCallback(() => {
    shouldListenRef.current = false
    window.clearTimeout(restartTimerRef.current)
    window.clearTimeout(startupTimerRef.current)
    try { recognitionRef.current?.abort() } catch { /* Recognition may already have stopped. */ }
    recognitionRef.current = null
    if (mountedRef.current) {
      setListening(false)
      setInterimTranscript('')
      setPermission((current) => current === 'requesting' ? 'not-requested' : current)
    }
  }, [])

  const clear = useCallback(() => {
    setFinalTranscript('')
    setInterimTranscript('')
    setError('')
    lastFinalRef.current = ''
  }, [])

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      shouldListenRef.current = false
      window.clearTimeout(restartTimerRef.current)
      window.clearTimeout(startupTimerRef.current)
      try { recognitionRef.current?.abort() } catch { /* Component is unmounting. */ }
    }
  }, [])

  return { supported, listening, permission, interimTranscript, finalTranscript, error, start, stop, clear }
}
