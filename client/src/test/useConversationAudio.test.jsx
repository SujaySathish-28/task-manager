import { act, renderHook, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { useConversationAudio } from '../hooks/useConversationAudio'

const mediaDevicesDescriptor = Object.getOwnPropertyDescriptor(navigator, 'mediaDevices')
let getUserMedia
let tracks

class WorkletContext {
  constructor() {
    this.state = 'running'
    this.sampleRate = 16000
    this.destination = {}
    this.audioWorklet = { addModule: vi.fn().mockResolvedValue(undefined) }
    this.resume = vi.fn().mockResolvedValue(undefined)
    this.close = vi.fn().mockResolvedValue(undefined)
    this.source = { connect: vi.fn(), disconnect: vi.fn() }
    this.gain = { gain: { value: 1 }, connect: vi.fn(), disconnect: vi.fn() }
    this.createMediaStreamSource = vi.fn(() => this.source)
    this.createGain = vi.fn(() => this.gain)
    WorkletContext.instances.push(this)
  }
}
WorkletContext.instances = []

class FakeWorkletNode {
  constructor(context, name, options) {
    this.context = context
    this.name = name
    this.options = options
    this.port = { onmessage: null, close: vi.fn() }
    this.connect = vi.fn()
    this.disconnect = vi.fn()
    FakeWorkletNode.instances.push(this)
  }
}
FakeWorkletNode.instances = []

const installMedia = () => {
  tracks = [{ enabled: true, stop: vi.fn() }]
  getUserMedia = vi.fn().mockResolvedValue({ getTracks: () => tracks })
  Object.defineProperty(navigator, 'mediaDevices', { configurable: true, value: { getUserMedia } })
}

const feed = (node, amplitude, frames) => {
  for (let index = 0; index < frames; index += 1) {
    node.port.onmessage({ data: new Float32Array(320).fill(amplitude) })
  }
}

describe('useConversationAudio', () => {
  beforeEach(() => {
    installMedia()
    WorkletContext.instances = []
    FakeWorkletNode.instances = []
    vi.stubGlobal('AudioContext', WorkletContext)
    vi.stubGlobal('AudioWorkletNode', FakeWorkletNode)
  })

  afterEach(() => {
    vi.unstubAllGlobals()
    if (mediaDevicesDescriptor) Object.defineProperty(navigator, 'mediaDevices', mediaDevicesDescriptor)
    else delete navigator.mediaDevices
  })

  it('starts one continuous stream and emits speech callbacks', async () => {
    const onUtterance = vi.fn()
    const onSpeechStart = vi.fn()
    const onSpeechCanceled = vi.fn()
    const { result } = renderHook(() => useConversationAudio({ onUtterance, onSpeechStart, onSpeechCanceled }))

    let started
    await act(async () => { started = await result.current.start() })
    expect(started).toBe(true)
    await waitFor(() => expect(result.current.active).toBe(true))
    expect(getUserMedia).toHaveBeenCalledTimes(1)
    expect(WorkletContext.instances[0].audioWorklet.addModule).toHaveBeenCalledWith('/voice-capture-worklet.js')
    expect(FakeWorkletNode.instances[0].name).toBe('taskflow-voice-capture')

    const node = FakeWorkletNode.instances[0]
    await act(async () => {
      feed(node, 0, 10)
      feed(node, 0.1, 20)
      feed(node, 0, 45)
    })

    expect(onSpeechStart).toHaveBeenCalled()
    expect(onUtterance).toHaveBeenCalledWith(expect.any(Blob))
    expect(onUtterance.mock.calls[0][0].type).toBe('audio/wav')
    expect(onSpeechCanceled).not.toHaveBeenCalled()
  })

  it('pauses and resumes the existing microphone stream', async () => {
    const { result } = renderHook(() => useConversationAudio())
    await act(async () => { await result.current.start() })

    act(() => result.current.pause())
    expect(tracks[0].enabled).toBe(false)

    act(() => result.current.resume())
    expect(tracks[0].enabled).toBe(true)
  })

  it('stops tracks and closes the audio graph', async () => {
    const { result } = renderHook(() => useConversationAudio())
    await act(async () => { await result.current.start() })
    const context = WorkletContext.instances[0]
    const node = FakeWorkletNode.instances[0]

    act(() => result.current.stop())

    expect(tracks[0].stop).toHaveBeenCalled()
    expect(node.port.close).toHaveBeenCalled()
    expect(context.close).toHaveBeenCalled()
    await waitFor(() => expect(result.current.active).toBe(false))
  })

  it('falls back to ScriptProcessor when AudioWorklet is unavailable', async () => {
    const onUtterance = vi.fn()
    class ProcessorContext {
      constructor() {
        this.state = 'running'
        this.sampleRate = 16000
        this.destination = {}
        this.resume = vi.fn().mockResolvedValue(undefined)
        this.close = vi.fn().mockResolvedValue(undefined)
        this.source = { connect: vi.fn(), disconnect: vi.fn() }
        this.gain = { gain: { value: 1 }, connect: vi.fn(), disconnect: vi.fn() }
        this.processor = { connect: vi.fn(), disconnect: vi.fn(), onaudioprocess: null }
        this.createMediaStreamSource = vi.fn(() => this.source)
        this.createGain = vi.fn(() => this.gain)
        this.createScriptProcessorCalls = 0
        ProcessorContext.instances.push(this)
      }

      createScriptProcessor() {
        this.createScriptProcessorCalls += 1
        return this.processor
      }
    }
    ProcessorContext.instances = []
    window.AudioContext = ProcessorContext
    window.AudioWorkletNode = undefined

    const { result } = renderHook(() => useConversationAudio({ onUtterance }))
    expect(result.current.supported).toBe(true)
    let started
    await act(async () => { started = await result.current.start() })
    expect(started).toBe(true)
    const context = ProcessorContext.instances[0]
    expect(context.createScriptProcessorCalls).toBe(1)

    const speech = new Float32Array(320).fill(0.1)
    const silence = new Float32Array(320)
    await act(async () => {
      for (let index = 0; index < 20; index += 1) {
        context.processor.onaudioprocess({ inputBuffer: { getChannelData: () => speech } })
      }
      for (let index = 0; index < 45; index += 1) {
        context.processor.onaudioprocess({ inputBuffer: { getChannelData: () => silence } })
      }
    })

    expect(onUtterance).toHaveBeenCalled()
  })
})
