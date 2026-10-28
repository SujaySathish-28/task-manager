export const CAPTURE_SAMPLE_RATE = 16000
export const CAPTURE_FRAME_SAMPLES = 320

const DEFAULTS = {
  sampleRate: CAPTURE_SAMPLE_RATE,
  frameSamples: CAPTURE_FRAME_SAMPLES,
  preRollMs: 400,
  silenceMs: 800,
  minSpeechMs: 180,
  maxUtteranceMs: 30000,
  onsetFrames: 5,
  minThreshold: 0.01,
  noiseMultiplier: 3,
  releaseMin: 0.006,
  releaseMultiplier: 1.6,
  bargeInMultiplier: 1.8,
  noiseFloorMin: 0.0015,
  noiseFloorMax: 0.02,
  noiseAdaptation: 0.02,
}

const clamp = (value, minimum, maximum) => Math.min(maximum, Math.max(minimum, value))

const frameRms = (samples) => {
  let sum = 0
  for (let index = 0; index < samples.length; index += 1) sum += samples[index] * samples[index]
  return Math.sqrt(sum / samples.length)
}

const mergeFrames = (frames, length) => {
  const samples = new Float32Array(length)
  let offset = 0
  for (const frame of frames) {
    samples.set(frame, offset)
    offset += frame.length
  }
  return samples
}

export function createVoiceSegmenter(options = {}) {
  const settings = { ...DEFAULTS, ...options }
  const frameMs = (settings.frameSamples / settings.sampleRate) * 1000
  const preRollFrames = Math.max(1, Math.ceil(settings.preRollMs / frameMs))

  let elapsedMs = 0
  let noiseFloor = 0.003
  let aboveFrames = 0
  let speaking = false
  let assistantSpeaking = false
  let speechStartedAt = 0
  let lastVoiceAt = 0
  let recentFrames = []
  let utteranceFrames = []
  let utteranceLength = 0

  const onsetThreshold = () => {
    const base = Math.max(settings.minThreshold, noiseFloor * settings.noiseMultiplier)
    return assistantSpeaking ? base * settings.bargeInMultiplier : base
  }

  const releaseThreshold = () => {
    const base = Math.max(settings.releaseMin, noiseFloor * settings.releaseMultiplier)
    return assistantSpeaking ? base * Math.sqrt(settings.bargeInMultiplier) : base
  }

  const resetSpeech = () => {
    speaking = false
    aboveFrames = 0
    speechStartedAt = 0
    lastVoiceAt = 0
    utteranceFrames = []
    utteranceLength = 0
  }

  const finishSpeech = () => {
    const durationMs = lastVoiceAt - speechStartedAt
    const samples = durationMs >= settings.minSpeechMs ? mergeFrames(utteranceFrames, utteranceLength) : null
    resetSpeech()
    if (!samples) return { type: 'speech-canceled' }
    return {
      type: 'utterance',
      samples,
      sampleRate: settings.sampleRate,
      durationMs: (samples.length / settings.sampleRate) * 1000,
    }
  }

  const push = (frame) => {
    if (!frame?.length) return { event: null, level: 0 }
    const rms = frameRms(frame)
    const level = clamp(rms / 0.15, 0, 1)
    const onset = onsetThreshold()
    elapsedMs += (frame.length / settings.sampleRate) * 1000

    recentFrames.push(frame)
    while (recentFrames.length > preRollFrames) recentFrames.shift()

    let event = null

    if (!speaking) {
      if (rms >= onset) {
        aboveFrames += 1
      } else {
        aboveFrames = 0
        noiseFloor = clamp(
          noiseFloor * (1 - settings.noiseAdaptation) + rms * settings.noiseAdaptation,
          settings.noiseFloorMin,
          settings.noiseFloorMax,
        )
      }

      if (aboveFrames >= settings.onsetFrames) {
        speaking = true
        speechStartedAt = elapsedMs - (aboveFrames - 1) * frameMs
        lastVoiceAt = elapsedMs
        utteranceFrames = recentFrames.slice()
        utteranceLength = utteranceFrames.reduce((total, item) => total + item.length, 0)
        event = { type: 'speech-start' }
      }
    }

    if (speaking) {
      if (!event) {
        utteranceFrames.push(frame)
        utteranceLength += frame.length
      }

      if (rms >= releaseThreshold()) {
        lastVoiceAt = elapsedMs
      }

      const silentFor = elapsedMs - lastVoiceAt
      if (silentFor >= settings.silenceMs || elapsedMs - speechStartedAt >= settings.maxUtteranceMs) {
        event = finishSpeech()
      }
    }

    return { event, level }
  }

  const setAssistantSpeaking = (value) => {
    assistantSpeaking = Boolean(value)
  }

  const reset = ({ keepNoiseFloor = false } = {}) => {
    resetSpeech()
    recentFrames = []
    elapsedMs = 0
    if (!keepNoiseFloor) noiseFloor = 0.003
  }

  return { push, reset, setAssistantSpeaking, get speaking() { return speaking } }
}

export function encodeWav(samples, sampleRate = CAPTURE_SAMPLE_RATE) {
  const buffer = new ArrayBuffer(44 + samples.length * 2)
  const view = new DataView(buffer)
  const writeText = (offset, text) => {
    for (let index = 0; index < text.length; index += 1) view.setUint8(offset + index, text.charCodeAt(index))
  }

  writeText(0, 'RIFF')
  view.setUint32(4, 36 + samples.length * 2, true)
  writeText(8, 'WAVE')
  writeText(12, 'fmt ')
  view.setUint32(16, 16, true)
  view.setUint16(20, 1, true)
  view.setUint16(22, 1, true)
  view.setUint32(24, sampleRate, true)
  view.setUint32(28, sampleRate * 2, true)
  view.setUint16(32, 2, true)
  view.setUint16(34, 16, true)
  writeText(36, 'data')
  view.setUint32(40, samples.length * 2, true)

  let offset = 44
  for (let index = 0; index < samples.length; index += 1) {
    const sample = clamp(samples[index], -1, 1)
    view.setInt16(offset, sample < 0 ? sample * 0x8000 : sample * 0x7fff, true)
    offset += 2
  }

  return new Blob([buffer], { type: 'audio/wav' })
}
