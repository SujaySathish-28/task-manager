import { useCallback, useEffect, useRef, useState } from 'react'

const getRecognitionConstructor = () => typeof window !== 'undefined' ? window.SpeechRecognition || window.webkitSpeechRecognition : null

export function useSpeechRecognition({ onFinalTranscript } = {}) {
  const recognitionRef = useRef(null)
  const attemptRef = useRef(0)
  const mountedRef = useRef(true)
  const submittedRef = useRef('')
  const callbackRef = useRef(onFinalTranscript)
  const permissionTimerRef = useRef(null)
  const [supported, setSupported] = useState(true)
  const [listening, setListening] = useState(false)
  const [permission, setPermission] = useState('not-requested')
  const [interimTranscript, setInterimTranscript] = useState('')
  const [finalTranscript, setFinalTranscript] = useState('')
  const [error, setError] = useState('')

  useEffect(() => { callbackRef.current = onFinalTranscript }, [onFinalTranscript])

  const stop = useCallback(() => {
    attemptRef.current += 1
    window.clearTimeout(permissionTimerRef.current)
    try { recognitionRef.current?.abort() } catch { /* browser may already have ended recognition */ }
    recognitionRef.current = null
    if (mountedRef.current) { setListening(false); setPermission((current) => current === 'requesting' ? 'not-requested' : current) }
  }, [])

  const start = useCallback(async () => {
    const Recognition = getRecognitionConstructor()
    if (!Recognition) { setSupported(false); setError('Speech recognition is not supported in this browser. Try Chrome or Edge.'); return }
    try {
      const permissionStatus = await navigator.permissions?.query({ name: 'microphone' })
      if (permissionStatus?.state === 'denied') {
        setPermission('denied')
        setError('Microphone access is blocked for this site. Allow it in the browser address-bar permissions, then try again.')
        return
      }
    } catch { /* Some browsers do not expose microphone permission state. */ }
    setError('')
    setFinalTranscript('')
    setInterimTranscript('')
    submittedRef.current = ''
    const attempt = ++attemptRef.current
    setPermission('requesting')
    permissionTimerRef.current = window.setTimeout(() => {
      if (attempt !== attemptRef.current || !mountedRef.current) return
      try { recognitionRef.current?.abort() } catch { /* recognition may already be closed */ }
      recognitionRef.current = null
      setPermission('denied')
      setListening(false)
      setError('Microphone permission timed out. Allow microphone access for this site, then try again. You can also use manual command input below.')
    }, 5000)
    try {
      if (attempt !== attemptRef.current || !mountedRef.current) return
      const recognition = new Recognition()
      recognition.continuous = false
      recognition.interimResults = true
      recognition.lang = 'en-US'
      recognition.onstart = () => { if (mountedRef.current) { window.clearTimeout(permissionTimerRef.current); setPermission('granted'); setListening(true) } }
      recognition.onresult = (event) => {
        let interim = ''
        let final = ''
        for (let index = event.resultIndex; index < event.results.length; index += 1) {
          const text = event.results[index][0].transcript
          if (event.results[index].isFinal) final += text
          else interim += text
        }
        if (interim && mountedRef.current) setInterimTranscript(interim)
        if (final.trim() && mountedRef.current) {
          const cleanFinal = final.trim()
          setFinalTranscript(cleanFinal)
          setInterimTranscript('')
          if (submittedRef.current !== cleanFinal) {
            submittedRef.current = cleanFinal
            callbackRef.current?.(cleanFinal)
          }
        }
      }
      recognition.onerror = (event) => {
        if (!mountedRef.current) return
        window.clearTimeout(permissionTimerRef.current)
        recognitionRef.current = null
        setListening(false)
        if (event.error === 'not-allowed' || event.error === 'service-not-allowed') { setPermission('denied'); setError('Microphone permission was denied. Allow microphone access and try again.') }
        else if (event.error === 'no-speech') setError('No speech detected. Try speaking after pressing the microphone.')
        else if (event.error === 'network') setError('Speech recognition needs a network connection.')
        else setError(`Speech recognition error: ${event.error}.`)
      }
      recognition.onend = () => {
        window.clearTimeout(permissionTimerRef.current)
        recognitionRef.current = null
        if (mountedRef.current) setListening(false)
      }
      recognitionRef.current = recognition
      recognition.start()
    } catch (requestError) {
      if (!mountedRef.current) return
      if (attempt !== attemptRef.current) return
      setPermission('denied')
      setListening(false)
      setError(requestError.name === 'NotAllowedError' ? 'Microphone permission was denied. Allow microphone access and try again.' : 'Microphone access could not be started.')
    }
  }, [])

  const clear = useCallback(() => { setFinalTranscript(''); setInterimTranscript(''); setError(''); submittedRef.current = '' }, [])

  useEffect(() => () => { mountedRef.current = false; window.clearTimeout(permissionTimerRef.current); recognitionRef.current?.abort() }, [])

  return { supported, listening, permission, interimTranscript, finalTranscript, error, start, stop, clear }
}