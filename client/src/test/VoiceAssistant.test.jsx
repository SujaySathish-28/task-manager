import { act, render, screen, waitFor } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { MemoryRouter } from 'react-router-dom'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import VoiceAssistant from '../pages/VoiceAssistant'

const voiceService = vi.hoisted(() => ({
  getVoiceServiceHealth: vi.fn(),
  chatWithAssistant: vi.fn(),
  chatWithAssistantAudio: vi.fn(),
  confirmAssistantAction: vi.fn(),
}))
const speechService = vi.hoisted(() => ({
  speak: vi.fn(),
  speakRemote: vi.fn(),
  speechSynthesisSupported: vi.fn(() => true),
  stopSpeaking: vi.fn(),
}))
const audioMock = vi.hoisted(() => ({
  onUtterance: null,
  onSpeechStart: null,
  onSpeechCanceled: null,
  start: vi.fn(),
  stop: vi.fn(),
  pause: vi.fn(),
  resume: vi.fn(),
  setAssistantSpeaking: vi.fn(),
  state: {},
}))

vi.mock('../services/voiceService', () => voiceService)
vi.mock('../services/speechService', () => speechService)
vi.mock('../hooks/useConversationAudio', () => ({
  useConversationAudio: ({ onUtterance, onSpeechStart, onSpeechCanceled }) => {
    audioMock.onUtterance = onUtterance
    audioMock.onSpeechStart = onSpeechStart
    audioMock.onSpeechCanceled = onSpeechCanceled
    return {
      ...audioMock.state,
      start: audioMock.start,
      stop: audioMock.stop,
      pause: audioMock.pause,
      resume: audioMock.resume,
      setAssistantSpeaking: audioMock.setAssistantSpeaking,
    }
  },
}))

const assistantResponse = (data = {}) => ({
  data: {
    success: true,
    data: {
      reply: 'Hello there.',
      language: 'en',
      transcript: '',
      actions: [],
      pendingConfirmation: null,
      requiresConfirmation: false,
      ...data,
    },
    message: data.reply || 'Hello there.',
  },
})

const deferred = () => {
  let resolve
  const promise = new Promise((done) => { resolve = done })
  return { promise, resolve }
}

const audioState = (overrides = {}) => ({
  supported: true,
  active: true,
  starting: false,
  permission: 'granted',
  error: '',
  level: 0,
  ...overrides,
})

const renderPage = () => render(<MemoryRouter><VoiceAssistant /></MemoryRouter>)

const startConversation = async (user) => {
  await user.click(screen.getByRole('button', { name: 'Start conversation' }))
  await waitFor(() => expect(audioMock.start).toHaveBeenCalled())
  await screen.findByRole('button', { name: 'Stop conversation' })
}

const submit = async (user, text = 'How are you?') => {
  await user.type(screen.getByLabelText('Message'), text)
  await user.click(screen.getByRole('button', { name: 'Send' }))
}

describe('VoiceAssistant', () => {
  beforeEach(() => {
    vi.clearAllMocks()
    audioMock.onUtterance = null
    audioMock.onSpeechStart = null
    audioMock.onSpeechCanceled = null
    audioMock.state = audioState()
    audioMock.start.mockResolvedValue(true)
    voiceService.getVoiceServiceHealth.mockResolvedValue({ data: { status: 'ok', assistantConfigured: true, ttsConfigured: true } })
    voiceService.chatWithAssistant.mockResolvedValue(assistantResponse())
    voiceService.chatWithAssistantAudio.mockResolvedValue(assistantResponse({ reply: 'Added milk to groceries.', transcript: 'Add milk to groceries' }))
    voiceService.confirmAssistantAction.mockResolvedValue({ data: { success: true, data: { reply: 'Deleted the task "Study".', action: { tool: 'delete_task' } }, message: 'Deleted the task "Study".' } })
    speechService.speak.mockImplementation((text, language, onDone) => {
      onDone?.()
      return true
    })
    speechService.speakRemote.mockResolvedValue('played')
  })

  it('offers one-click hands-free conversation and typed chat', () => {
    renderPage()
    expect(screen.getByRole('heading', { name: 'AI Assistant' })).toBeInTheDocument()
    expect(screen.getByRole('button', { name: 'Start conversation' })).toBeEnabled()
    expect(screen.getByLabelText('Message')).toBeInTheDocument()
    expect(screen.getByRole('button', { name: 'Send' })).toBeDisabled()
    expect(screen.queryByRole('button', { name: 'Record voice message' })).not.toBeInTheDocument()
    expect(screen.queryByRole('button', { name: 'Stop and send' })).not.toBeInTheDocument()
    expect(screen.getByText(/Press Start conversation and speak naturally/)).toBeInTheDocument()
  })

  it('starts the microphone once and sends spoken turns without any buttons', async () => {
    const user = userEvent.setup()
    renderPage()
    await startConversation(user)
    expect(audioMock.start).toHaveBeenCalledTimes(1)

    await act(async () => {
      await audioMock.onUtterance(new Blob(['wav'], { type: 'audio/wav' }))
    })

    expect(voiceService.chatWithAssistantAudio).toHaveBeenCalledWith(
      expect.any(Blob),
      expect.objectContaining({ history: [], timezone: expect.any(String), language: 'en' }),
    )
    expect(await screen.findByText('Add milk to groceries')).toBeInTheDocument()
    expect(screen.getByText('Added milk to groceries.')).toBeInTheDocument()
    expect(speechService.speakRemote).toHaveBeenCalledWith('Added milk to groceries.', 'en')
    await waitFor(() => expect(screen.getByText(/Listening… speak naturally/)).toBeInTheDocument())
  })

  it('keeps listening after a silent segment', async () => {
    const user = userEvent.setup()
    renderPage()
    await startConversation(user)

    await act(async () => { audioMock.onSpeechStart() })
    expect(screen.getByText('Hearing you…')).toBeInTheDocument()

    await act(async () => { audioMock.onSpeechCanceled() })
    expect(screen.getByText(/Listening… speak naturally/)).toBeInTheDocument()
    expect(audioMock.start).toHaveBeenCalledTimes(1)
  })

  it('stops speaking when the user interrupts and accepts the next spoken turn', async () => {
    const firstSpeech = deferred()
    speechService.speakRemote.mockReturnValueOnce(firstSpeech.promise)
    const user = userEvent.setup()
    renderPage()
    await startConversation(user)

    let firstTurn
    await act(async () => {
      firstTurn = audioMock.onUtterance(new Blob(['first'], { type: 'audio/wav' }))
      await Promise.resolve()
    })
    await screen.findByText('Added milk to groceries.')
    await waitFor(() => expect(speechService.speakRemote).toHaveBeenCalled())

    speechService.stopSpeaking.mockClear()
    await act(async () => { audioMock.onSpeechStart() })
    expect(speechService.stopSpeaking).toHaveBeenCalled()
    expect(screen.getByText('Hearing you…')).toBeInTheDocument()

    firstSpeech.resolve('canceled')
    await act(async () => { await firstTurn })

    await act(async () => {
      await audioMock.onUtterance(new Blob(['second'], { type: 'audio/wav' }))
    })
    await waitFor(() => expect(voiceService.chatWithAssistantAudio).toHaveBeenCalledTimes(2))
    await waitFor(() => expect(screen.getByText(/Listening… speak naturally/)).toBeInTheDocument())
  })

  it('stops the microphone when the conversation ends', async () => {
    const user = userEvent.setup()
    renderPage()
    await startConversation(user)

    await user.click(screen.getByRole('button', { name: 'Stop conversation' }))

    expect(audioMock.stop).toHaveBeenCalled()
    expect(screen.getByRole('button', { name: 'Start conversation' })).toBeInTheDocument()
    expect(screen.getByText(/Press Start conversation and speak naturally/)).toBeInTheDocument()
  })

  it('pauses listening until a destructive action is resolved', async () => {
    voiceService.chatWithAssistantAudio.mockResolvedValue(assistantResponse({
      reply: 'Delete the task "Study"? Please confirm.',
      pendingConfirmation: { id: 'pending-1', tool: 'delete_task', description: 'Delete the task "Study".' },
      requiresConfirmation: true,
    }))
    const user = userEvent.setup()
    renderPage()
    await startConversation(user)

    await act(async () => {
      await audioMock.onUtterance(new Blob(['delete'], { type: 'audio/wav' }))
    })

    expect(await screen.findByRole('group', { name: 'Confirmation required' })).toBeInTheDocument()
    expect(audioMock.pause).toHaveBeenCalled()
    expect(screen.getByText(/Listening paused/)).toBeInTheDocument()

    audioMock.resume.mockClear()
    await user.click(screen.getByRole('button', { name: 'Confirm' }))

    expect(await screen.findByText('Deleted the task "Study".')).toBeInTheDocument()
    await waitFor(() => expect(audioMock.resume).toHaveBeenCalled())
  })

  it('resumes listening after a pending action is cancelled', async () => {
    voiceService.chatWithAssistantAudio.mockResolvedValue(assistantResponse({
      reply: 'Delete the task "Study"? Please confirm.',
      pendingConfirmation: { id: 'pending-1', tool: 'delete_task', description: 'Delete the task "Study".' },
      requiresConfirmation: true,
    }))
    const user = userEvent.setup()
    renderPage()
    await startConversation(user)
    await act(async () => {
      await audioMock.onUtterance(new Blob(['delete'], { type: 'audio/wav' }))
    })
    await screen.findByRole('group', { name: 'Confirmation required' })

    audioMock.resume.mockClear()
    await user.click(screen.getByRole('button', { name: 'Cancel' }))

    expect(await screen.findByText('Cancelled. Nothing was changed.')).toBeInTheDocument()
    expect(voiceService.confirmAssistantAction).not.toHaveBeenCalled()
    await waitFor(() => expect(audioMock.resume).toHaveBeenCalled())
  })

  it('sends typed messages and keeps conversation history', async () => {
    const user = userEvent.setup()
    renderPage()
    await submit(user, 'First question')
    await screen.findByText('Hello there.')
    await submit(user, 'Second question')
    await waitFor(() => expect(voiceService.chatWithAssistant).toHaveBeenCalledTimes(2))

    const payload = voiceService.chatWithAssistant.mock.calls[1][0]
    expect(payload.history).toEqual([
      { role: 'user', content: 'First question' },
      { role: 'assistant', content: 'Hello there.' },
    ])
  })

  it('speaks typed replies with ElevenLabs in the detected language', async () => {
    voiceService.chatWithAssistant.mockResolvedValue(assistantResponse({ reply: 'नमस्ते!', language: 'hi' }))
    const user = userEvent.setup()
    renderPage()
    await submit(user)

    await waitFor(() => expect(speechService.speakRemote).toHaveBeenCalledWith('नमस्ते!', 'hi'))
  })

  it('falls back to browser speech when ElevenLabs is not configured', async () => {
    voiceService.getVoiceServiceHealth.mockResolvedValue({ data: { status: 'ok', assistantConfigured: true, ttsConfigured: false } })
    const user = userEvent.setup()
    renderPage()
    await submit(user)

    await waitFor(() => expect(speechService.speak).toHaveBeenCalledWith('Hello there.', 'en', expect.any(Function)))
    expect(speechService.speakRemote).not.toHaveBeenCalled()
  })

  it('stays silent when the user mutes the voice', async () => {
    const user = userEvent.setup()
    renderPage()
    await user.click(screen.getByRole('button', { name: 'Mute voice' }))
    expect(screen.getByRole('button', { name: 'Start conversation' })).toBeDisabled()

    await submit(user)
    await screen.findByText('Hello there.')

    expect(speechService.speakRemote).not.toHaveBeenCalled()
    expect(speechService.speak).not.toHaveBeenCalled()
  })

  it('shows a clear error when the assistant request fails', async () => {
    voiceService.chatWithAssistant.mockRejectedValue({ response: { data: { detail: 'The assistant provider is unavailable right now.' } } })
    const user = userEvent.setup()
    renderPage()
    await submit(user)

    expect(await screen.findByRole('alert')).toHaveTextContent('The assistant provider is unavailable right now.')
    expect(screen.getByText('How are you?')).toBeInTheDocument()
  })

  it('shows microphone errors from the audio hook', () => {
    audioMock.state = audioState({ active: false, error: 'Microphone access was denied. Allow microphone access for this site and try again.' })
    renderPage()
    expect(screen.getByRole('alert')).toHaveTextContent('Microphone access was denied.')
  })

  it('disables hands-free mode when audio capture is unsupported', () => {
    audioMock.state = audioState({ supported: false, active: false })
    renderPage()
    expect(screen.getByRole('button', { name: 'Start conversation' })).toBeDisabled()
    expect(screen.getByText(/Audio recording is not supported/)).toBeInTheDocument()
  })

  it('clears the conversation on demand', async () => {
    const user = userEvent.setup()
    renderPage()
    await submit(user)
    await screen.findByText('Hello there.')

    await user.click(screen.getByRole('button', { name: 'Clear chat' }))
    expect(screen.queryByText('Hello there.')).not.toBeInTheDocument()
    expect(screen.getByRole('heading', { name: 'How can I help?' })).toBeInTheDocument()
    expect(audioMock.stop).toHaveBeenCalled()
    expect(speechService.stopSpeaking).toHaveBeenCalled()
  })

  it('warns when the AI provider is not configured', async () => {
    voiceService.getVoiceServiceHealth.mockResolvedValue({ data: { status: 'ok', assistantConfigured: false, ttsConfigured: false } })
    renderPage()

    expect(await screen.findByText(/Add LLM_API_KEY and ELEVENLABS_API_KEY/)).toBeInTheDocument()
  })
})
