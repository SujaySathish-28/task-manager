import { useCallback, useEffect, useRef, useState } from 'react'

const getMimeType = () => {
  const candidates = ['audio/webm;codecs=opus', 'audio/webm', 'audio/ogg;codecs=opus']
  return candidates.find((type) => typeof MediaRecorder !== 'undefined' && MediaRecorder.isTypeSupported(type)) || ''
}

export function useVoiceRecorder({ onRecordingComplete } = {}) {
  const mediaRecorderRef = useRef(null)
  const streamRef = useRef(null)
  const chunksRef = useRef([])
  const callbackRef = useRef(onRecordingComplete)
  const [supported, setSupported] = useState(typeof navigator !== 'undefined' && Boolean(navigator.mediaDevices?.getUserMedia && window.MediaRecorder))
  const [recording, setRecording] = useState(false)
  const [permission, setPermission] = useState('not-requested')
  const [error, setError] = useState('')

  useEffect(() => { callbackRef.current = onRecordingComplete }, [onRecordingComplete])

  const stop = useCallback(() => {
    if (mediaRecorderRef.current?.state === 'recording') mediaRecorderRef.current.stop()
    streamRef.current?.getTracks().forEach((track) => track.stop())
    setRecording(false)
  }, [])

  const start = useCallback(async () => {
    if (!supported) { setError('Audio recording is not supported in this browser.'); return }
    setError('')
    try {
      const stream = await navigator.mediaDevices.getUserMedia({ audio: true })
      const mimeType = getMimeType()
      const recorder = new MediaRecorder(stream, mimeType ? { mimeType } : undefined)
      chunksRef.current = []
      streamRef.current = stream
      mediaRecorderRef.current = recorder
      recorder.ondataavailable = (event) => { if (event.data.size > 0) chunksRef.current.push(event.data) }
      recorder.onerror = () => { setError('The browser could not record audio.'); stop() }
      recorder.onstop = async () => {
        const blob = new Blob(chunksRef.current, { type: recorder.mimeType || mimeType || 'audio/webm' })
        stream.getTracks().forEach((track) => track.stop())
        streamRef.current = null
        mediaRecorderRef.current = null
        if (blob.size > 0) await callbackRef.current?.(blob)
      }
      recorder.start()
      setPermission('granted')
      setRecording(true)
    } catch (requestError) {
      setPermission('denied')
      setRecording(false)
      setError(requestError.name === 'NotAllowedError' ? 'Microphone access was denied. Allow microphone access for this site and try again.' : 'Microphone recording could not be started.')
    }
  }, [stop, supported])

  useEffect(() => () => { streamRef.current?.getTracks().forEach((track) => track.stop()); mediaRecorderRef.current?.stop() }, [])

  return { supported, recording, permission, error, start, stop }
}
