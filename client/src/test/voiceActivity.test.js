import { describe, expect, it } from 'vitest'
import { CAPTURE_FRAME_SAMPLES, CAPTURE_SAMPLE_RATE, createVoiceSegmenter, encodeWav } from '../audio/voiceActivity'

const frame = (amplitude) => new Float32Array(CAPTURE_FRAME_SAMPLES).fill(amplitude)

const feed = (segmenter, amplitude, frames, events = []) => {
  for (let index = 0; index < frames; index += 1) {
    const result = segmenter.push(frame(amplitude))
    if (result.event) events.push(result.event)
  }
  return events
}

describe('voice segmenter', () => {
  it('detects speech and finalizes an utterance after silence', () => {
    const segmenter = createVoiceSegmenter({ preRollMs: 200, silenceMs: 200, minSpeechMs: 100 })
    const events = feed(segmenter, 0, 20)
    feed(segmenter, 0.1, 15, events)
    expect(events[0]?.type).toBe('speech-start')

    feed(segmenter, 0, 12, events)
    const utterance = events.find((event) => event.type === 'utterance')
    expect(utterance).toBeDefined()
    expect(utterance.sampleRate).toBe(CAPTURE_SAMPLE_RATE)
    expect(utterance.durationMs).toBeGreaterThan(300)
    expect(utterance.samples.length).toBeGreaterThan(CAPTURE_FRAME_SAMPLES * 10)
  })

  it('discards a short noise spike without producing an utterance', () => {
    const segmenter = createVoiceSegmenter({ silenceMs: 100, minSpeechMs: 200, onsetFrames: 3 })
    const events = feed(segmenter, 0.1, 3)
    feed(segmenter, 0, 8, events)

    expect(events.some((event) => event.type === 'speech-start')).toBe(true)
    expect(events.some((event) => event.type === 'utterance')).toBe(false)
    expect(events.at(-1)?.type).toBe('speech-canceled')
  })

  it('ends an utterance that reaches the maximum duration', () => {
    const segmenter = createVoiceSegmenter({ minSpeechMs: 100, maxUtteranceMs: 200 })
    const events = feed(segmenter, 0.1, 15)

    expect(events.at(-1)?.type).toBe('utterance')
  })

  it('does not report silence as speech', () => {
    const segmenter = createVoiceSegmenter()
    const events = feed(segmenter, 0, 100)
    expect(events).toEqual([])
  })
})

describe('encodeWav', () => {
  it('writes a mono 16-bit WAV header and samples', async () => {
    const blob = encodeWav(Float32Array.from([0, 0.5, -0.5]), 16000)
    expect(blob.type).toBe('audio/wav')

    const view = new DataView(await blob.arrayBuffer())
    const text = (offset, length) => String.fromCharCode(...new Uint8Array(view.buffer, offset, length))
    expect(text(0, 4)).toBe('RIFF')
    expect(text(8, 4)).toBe('WAVE')
    expect(text(36, 4)).toBe('data')
    expect(view.getUint16(22, true)).toBe(1)
    expect(view.getUint32(24, true)).toBe(16000)
    expect(view.getUint16(34, true)).toBe(16)
    expect(view.getUint32(40, true)).toBe(6)
  })
})
