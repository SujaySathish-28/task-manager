import { useCallback, useEffect, useRef, useState } from 'react'
import { CAPTURE_FRAME_SAMPLES, CAPTURE_SAMPLE_RATE, createVoiceSegmenter, encodeWav } from '../audio/voiceActivity'

const WORKLET_NAME = 'taskflow-voice-capture'
const LEVEL_INTERVAL_MS = 100

const audioContextClass = () => (typeof window === 'undefined' ? null : window.AudioContext || window.webkitAudioContext)

const isSupported = () => {
  if (typeof navigator === 'undefined' || !navigator.mediaDevices?.getUserMedia) return false
  const Context = audioContextClass()
  if (!Context) return false
  return typeof window.AudioWorkletNode !== 'undefined' || typeof Context.prototype.createScriptProcessor === 'function'
}

const resample = (input, inputRate, outputRate = CAPTURE_SAMPLE_RATE) => {
  if (!input.length || inputRate === outputRate) return input
  const ratio = inputRate / outputRate
  const length = Math.max(1, Math.floor(input.length / ratio))
  const output = new Float32Array(length)
  for (let index = 0; index < length; index += 1) {
    const position = index * ratio
    const left = Math.floor(position)
    const fraction = position - left
    const right = Math.min(left + 1, input.length - 1)
    output[index] = input[left] * (1 - fraction) + input[right] * fraction
  }
  return output
}

export function useConversationAudio({ onUtterance, onSpeechStart, onSpeechCanceled } = {}) {
  const [supported] = useState(isSupported)
  const [active, setActive] = useState(false)
  const [starting, setStarting] = useState(false)
  const [permission, setPermission] = useState('not-requested')
  const [error, setError] = useState('')
  const [level, setLevel] = useState(0)
  const activeRef = useRef(false)
  const startingRef = useRef(false)
  const pausedRef = useRef(false)
  const assistantSpeakingRef = useRef(false)
  const speechActiveRef = useRef(false)
  const mountedRef = useRef(true)
  const attemptRef = useRef(0)
  const streamRef = useRef(null)
  const contextRef = useRef(null)
  const sourceRef = useRef(null)
  const gainRef = useRef(null)
  const workletRef = useRef(null)
  const processorRef = useRef(null)
  const segmenterRef = useRef(null)
  const pendingFramesRef = useRef(new Float32Array(0))
  const levelAtRef = useRef(0)
  const utteranceRef = useRef(onUtterance)
  const speechStartRef = useRef(onSpeechStart)
  const speechCanceledRef = useRef(onSpeechCanceled)

  useEffect(() => {
    utteranceRef.current = onUtterance
    speechStartRef.current = onSpeechStart
    speechCanceledRef.current = onSpeechCanceled
  }, [onSpeechCanceled, onSpeechStart, onUtterance])

  const cleanupResources = useCallback(() => {
    const worklet = workletRef.current
    if (worklet) {
      worklet.port.onmessage = null
      try { worklet.port.close() } catch { }
      try { worklet.disconnect() } catch { }
    }
    workletRef.current = null

    const processor = processorRef.current
    if (processor) {
      processor.onaudioprocess = null
      try { processor.disconnect() } catch { }
    }
    processorRef.current = null

    try { sourceRef.current?.disconnect() } catch { }
    sourceRef.current = null
    try { gainRef.current?.disconnect() } catch { }
    gainRef.current = null

    streamRef.current?.getTracks().forEach((track) => track.stop())
    streamRef.current = null

    const context = contextRef.current
    contextRef.current = null
    if (context && context.state !== 'closed') {
      try { context.close().catch(() => {}) } catch { }
    }

    segmenterRef.current = null
    pendingFramesRef.current = new Float32Array(0)
    pausedRef.current = false
    speechActiveRef.current = false
  }, [])

  const dispatchEvent = useCallback((event) => {
    if (!event) return
    if (event.type === 'speech-start') {
      speechActiveRef.current = true
      speechStartRef.current?.()
      return
    }
    speechActiveRef.current = false
    if (event.type === 'utterance') {
      utteranceRef.current?.(encodeWav(event.samples, event.sampleRate))
    } else if (event.type === 'speech-canceled') {
      speechCanceledRef.current?.()
    }
  }, [])

  const processSamples = useCallback((input, inputRate, attempt) => {
    if (attempt !== attemptRef.current || !activeRef.current || pausedRef.current || !mountedRef.current) return
    const segmenter = segmenterRef.current
    if (!segmenter) return

    const resampled = resample(input, inputRate)
    const pending = pendingFramesRef.current
    const combined = new Float32Array(pending.length + resampled.length)
    combined.set(pending)
    combined.set(resampled, pending.length)

    let offset = 0
    let latestLevel = null
    while (combined.length - offset >= CAPTURE_FRAME_SAMPLES) {
      const frame = combined.slice(offset, offset + CAPTURE_FRAME_SAMPLES)
      offset += CAPTURE_FRAME_SAMPLES
      const result = segmenter.push(frame)
      latestLevel = result.level
      if (result.event) {
        dispatchEvent(result.event)
        if (result.event.type !== 'speech-start') latestLevel = 0
      }
    }
    pendingFramesRef.current = combined.slice(offset)

    const now = performance.now()
    if (latestLevel !== null && now - levelAtRef.current >= LEVEL_INTERVAL_MS) {
      levelAtRef.current = now
      setLevel(latestLevel)
    }
  }, [dispatchEvent])

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      attemptRef.current += 1
      activeRef.current = false
      cleanupResources()
    }
  }, [cleanupResources])

  const start = useCallback(async () => {
    if (!supported || activeRef.current || startingRef.current) return false
    const attempt = attemptRef.current + 1
    attemptRef.current = attempt
    startingRef.current = true
    setStarting(true)
    setError('')

    try {
      const Context = audioContextClass()
      const context = new Context()
      contextRef.current = context
      try { await context.resume() } catch {}
      if (attempt !== attemptRef.current) {
        cleanupResources()
        return false
      }

      const stream = await navigator.mediaDevices.getUserMedia({
        audio: { echoCancellation: true, noiseSuppression: true, autoGainControl: true },
      })
      if (attempt !== attemptRef.current) {
        stream.getTracks().forEach((track) => track.stop())
        return false
      }
      streamRef.current = stream

      const source = context.createMediaStreamSource(stream)
      sourceRef.current = source
      const gain = context.createGain()
      gain.gain.value = 0
      gain.connect(context.destination)
      gainRef.current = gain
      segmenterRef.current = createVoiceSegmenter()
      segmenterRef.current.setAssistantSpeaking(assistantSpeakingRef.current)
      pendingFramesRef.current = new Float32Array(0)
      levelAtRef.current = 0

      let processorReady = false
      if (context.audioWorklet && typeof AudioWorkletNode !== 'undefined') {
        try {
          await context.audioWorklet.addModule(`${import.meta.env.BASE_URL || '/'}voice-capture-worklet.js`)
          if (attempt !== attemptRef.current) {
            cleanupResources()
            return false
          }
          const worklet = new AudioWorkletNode(context, WORKLET_NAME, { numberOfChannels: 1 })
          worklet.port.onmessage = (event) => processSamples(event.data, context.sampleRate, attempt)
          source.connect(worklet)
          worklet.connect(gain)
          workletRef.current = worklet
          processorReady = true
        } catch { }
      }

      if (!processorReady) {
        const processor = context.createScriptProcessor(4096, 1, 1)
        processor.onaudioprocess = (event) => {
          processSamples(new Float32Array(event.inputBuffer.getChannelData(0)), context.sampleRate, attempt)
        }
        source.connect(processor)
        processor.connect(gain)
        processorRef.current = processor
      }

      if (attempt !== attemptRef.current) {
        cleanupResources()
        return false
      }

      activeRef.current = true
      pausedRef.current = false
      if (mountedRef.current) {
        setActive(true)
        setPermission('granted')
      }
      return true
    } catch (requestError) {
      if (attempt !== attemptRef.current) return false
      cleanupResources()
      if (mountedRef.current) {
        setActive(false)
        setPermission(requestError?.name === 'NotAllowedError' ? 'denied' : 'error')
        setError(requestError?.name === 'NotAllowedError'
          ? 'Microphone access was denied. Allow microphone access for this site and try again.'
          : 'Could not start the microphone. Check that it is connected and not used by another app.')
      }
      return false
    } finally {
      if (attempt === attemptRef.current) {
        startingRef.current = false
        if (mountedRef.current) setStarting(false)
      }
    }
  }, [cleanupResources, processSamples, supported])

  const stop = useCallback(() => {
    attemptRef.current += 1
    startingRef.current = false
    activeRef.current = false
    cleanupResources()
    if (mountedRef.current) {
      setActive(false)
      setStarting(false)
      setLevel(0)
    }
  }, [cleanupResources])

  const pause = useCallback(() => {
    if (!activeRef.current || pausedRef.current) return
    pausedRef.current = true
    segmenterRef.current?.reset()
    streamRef.current?.getTracks().forEach((track) => { track.enabled = false })
    if (mountedRef.current) setLevel(0)
  }, [])

  const resume = useCallback(() => {
    if (!activeRef.current) return
    pausedRef.current = false
    segmenterRef.current?.reset()
    pendingFramesRef.current = new Float32Array(0)
    streamRef.current?.getTracks().forEach((track) => { track.enabled = true })
  }, [])

  const setAssistantSpeaking = useCallback((value) => {
    assistantSpeakingRef.current = Boolean(value)
    segmenterRef.current?.setAssistantSpeaking(assistantSpeakingRef.current)
  }, [])

  return {
    supported,
    active,
    starting,
    permission,
    error,
    level,
    start,
    stop,
    pause,
    resume,
    setAssistantSpeaking,
  }
}
