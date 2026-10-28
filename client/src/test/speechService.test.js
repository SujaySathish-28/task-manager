import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { speakRemote, stopSpeaking } from '../services/speechService'

const voiceService = vi.hoisted(() => ({ synthesizeSpeech: vi.fn() }))
vi.mock('../services/voiceService', () => voiceService)

const deferred = () => {
  let resolve
  const promise = new Promise((done) => { resolve = done })
  return { promise, resolve }
}

class FakeAudio {
  constructor(url) {
    this.url = url
    FakeAudio.instances.push(this)
  }

  play() {
    this.onended?.()
    return Promise.resolve()
  }

  pause() {}
}

FakeAudio.instances = []

describe('speechService', () => {
  beforeEach(() => {
    vi.clearAllMocks()
    FakeAudio.instances = []
    vi.stubGlobal('Audio', FakeAudio)
    URL.createObjectURL = vi.fn(() => 'blob:voice')
    URL.revokeObjectURL = vi.fn()
  })

  afterEach(() => {
    stopSpeaking()
    vi.unstubAllGlobals()
  })

  it('resolves remote speech immediately when stopped before audio arrives', async () => {
    const synthesis = deferred()
    voiceService.synthesizeSpeech.mockReturnValue(synthesis.promise)
    const playback = speakRemote('Hello', 'en')

    stopSpeaking()
    await expect(playback).resolves.toBe('canceled')

    synthesis.resolve({ data: new Blob(['audio'], { type: 'audio/mpeg' }), headers: {} })
    await Promise.resolve()
    expect(FakeAudio.instances).toHaveLength(0)
  })

  it('plays remote speech and reports completion', async () => {
    const onDone = vi.fn()
    voiceService.synthesizeSpeech.mockResolvedValue({ data: new Blob(['audio'], { type: 'audio/mpeg' }), headers: {} })

    await expect(speakRemote('Hello', 'en', onDone)).resolves.toBe('played')
    expect(onDone).toHaveBeenCalled()
    expect(FakeAudio.instances).toHaveLength(1)
    expect(URL.revokeObjectURL).toHaveBeenCalledWith('blob:voice')
  })

  it('reports a synthesis failure', async () => {
    voiceService.synthesizeSpeech.mockRejectedValue(new Error('offline'))
    await expect(speakRemote('Hello', 'en')).resolves.toBe('failed')
  })
})
