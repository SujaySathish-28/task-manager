import { render, screen, waitFor } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { MemoryRouter } from 'react-router-dom'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import VoiceAssistant from '../pages/VoiceAssistant'

const voiceService = vi.hoisted(() => ({
  getVoiceServiceHealth: vi.fn(),
  interpretVoiceAudio: vi.fn(),
  interpretVoiceCommand: vi.fn(),
  transcribeVoiceAudio: vi.fn(),
}))
const speechService = vi.hoisted(() => ({
  speak: vi.fn(() => true),
  speakRemote: vi.fn(() => Promise.resolve(false)),
  speechSynthesisSupported: vi.fn(() => true),
  stopSpeaking: vi.fn(),
}))

const taskService = vi.hoisted(() => ({ listTasks: vi.fn() }))
const todoService = vi.hoisted(() => ({ listTodoLists: vi.fn() }))

vi.mock('../services/voiceService', () => voiceService)
vi.mock('../services/speechService', () => speechService)
vi.mock('../services/taskService', () => taskService)
vi.mock('../services/todoService', () => todoService)

const body = (data, message = '') => ({ data: { success: true, data, error: null, message } })

const previewBody = (command, overrides = {}) => body({
  command,
  needsClarification: false,
  requiresConfirmation: true,
  result: null,
  transcript: 'Create a task named Study',
  language: 'en',
  ...overrides,
})

const executedBody = (command, overrides = {}) => body({
  command,
  needsClarification: false,
  requiresConfirmation: false,
  result: { message: 'Your task has been created.' },
  language: 'en',
  ...overrides,
}, 'Your task has been created.')

const renderPage = () => render(<MemoryRouter><VoiceAssistant /></MemoryRouter>)

const submitCommand = async (user, text = 'Create a task named Study') => {
  await user.type(screen.getByLabelText('Manual voice command'), text)
  await user.click(screen.getByRole('button', { name: 'Send' }))
}

describe('VoiceAssistant', () => {
  beforeEach(() => {
    vi.clearAllMocks()
    voiceService.getVoiceServiceHealth.mockResolvedValue({ data: { status: 'ok', aiConfigured: true, ttsConfigured: false } })
    voiceService.interpretVoiceCommand.mockResolvedValue(previewBody({ action: 'create_task', target: 'task', title: 'Study', dueDateTime: null, listName: null }))
    voiceService.interpretVoiceAudio.mockResolvedValue(previewBody({ action: 'create_task', target: 'task', title: 'Study', dueDateTime: null, listName: null }))
    voiceService.transcribeVoiceAudio.mockResolvedValue({ data: { transcript: 'Create a task named Study' } })
    speechService.speakRemote.mockResolvedValue(false)
    taskService.listTasks.mockImplementation(({ status }) => Promise.resolve(body({
      tasks: status === 'Pending'
        ? [{ _id: 'p1', title: 'Finish report', status: 'Pending', dueDateTime: null }]
        : [{ _id: 'p2', title: 'Review notes', status: 'In Progress', dueDateTime: '2026-11-01T09:00:00.000Z' }],
    })))
    todoService.listTodoLists.mockResolvedValue(body({ lists: [{ _id: 'l1', name: 'Weekly groceries', progress: { completed: 1, total: 3 } }] }))
  })

  afterEach(() => {
    delete globalThis.navigator.mediaDevices
    delete globalThis.MediaRecorder
    delete globalThis.SpeechRecognition
    delete globalThis.webkitSpeechRecognition
  })

  it('always offers manual command input as a fallback', () => {
    renderPage()
    expect(screen.getByLabelText('Manual voice command')).toBeInTheDocument()
    expect(screen.getByRole('button', { name: 'Send' })).toBeInTheDocument()
  })

  it('shows unfinished tasks and To-Do lists in the dashboard', async () => {
    renderPage()

    expect(await screen.findByRole('heading', { name: 'Still to do' })).toBeInTheDocument()
    expect(await screen.findByText('Finish report')).toBeInTheDocument()
    expect(screen.getByText('Review notes')).toBeInTheDocument()
    expect(screen.getByText('Weekly groceries')).toBeInTheDocument()
    expect(screen.getByText('1/3')).toBeInTheDocument()
  })

  it('previews an interpreted command instead of executing it', async () => {
    const user = userEvent.setup()
    renderPage()
    await submitCommand(user)

    expect(await screen.findByRole('heading', { name: 'create task' })).toBeInTheDocument()
    expect(screen.getByText('Study')).toBeInTheDocument()
    expect(voiceService.interpretVoiceCommand).toHaveBeenCalledTimes(1)
    expect(voiceService.interpretVoiceCommand.mock.calls[0][0]).toMatchObject({ transcript: 'Create a task named Study' })
    expect(voiceService.interpretVoiceCommand.mock.calls[0][0].timezone).toBeTruthy()
  })

  it('sends the transcript only, never a confirmed flag, on the first request', async () => {
    const user = userEvent.setup()
    renderPage()
    await submitCommand(user)
    await screen.findByRole('heading', { name: 'create task' })

    const payload = voiceService.interpretVoiceCommand.mock.calls[0][0]
    expect(payload.confirmed).toBeUndefined()
    expect(payload.command).toBeUndefined()
  })

  it('confirms a previewed command with a stable command id', async () => {
    const user = userEvent.setup()
    renderPage()
    await submitCommand(user)
    await screen.findByRole('heading', { name: 'create task' })

    voiceService.interpretVoiceCommand.mockResolvedValue(executedBody({ action: 'create_task', target: 'task', title: 'Study' }))
    await user.click(screen.getByRole('button', { name: 'Confirm' }))

    await waitFor(() => expect(voiceService.interpretVoiceCommand).toHaveBeenCalledTimes(2))
    const confirmation = voiceService.interpretVoiceCommand.mock.calls[1][0]
    expect(confirmation.confirmed).toBe(true)
    expect(confirmation.command).toMatchObject({ action: 'create_task', title: 'Study' })
    expect(typeof confirmation.commandId).toBe('string')
    expect(confirmation.commandId.length).toBeGreaterThan(0)
  })

  it('keeps the same command id when a confirmation is retried', async () => {
    const user = userEvent.setup()
    renderPage()
    await submitCommand(user)
    await screen.findByRole('heading', { name: 'create task' })

    voiceService.interpretVoiceCommand
      .mockRejectedValueOnce({ response: { data: { error: { message: 'Network hiccup.' } } } })
      .mockResolvedValueOnce(executedBody({ action: 'create_task', target: 'task', title: 'Study' }))

    await user.click(screen.getByRole('button', { name: 'Confirm' }))
    await screen.findByText('Network hiccup.')
    await user.click(screen.getByRole('button', { name: 'Confirm' }))

    await waitFor(() => expect(voiceService.interpretVoiceCommand).toHaveBeenCalledTimes(3))
    const firstId = voiceService.interpretVoiceCommand.mock.calls[1][0].commandId
    const secondId = voiceService.interpretVoiceCommand.mock.calls[2][0].commandId
    expect(typeof firstId).toBe('string')
    expect(secondId).toBe(firstId)
  })

  it('does not run anything when a preview is cancelled', async () => {
    const user = userEvent.setup()
    renderPage()
    await submitCommand(user)
    await screen.findByRole('heading', { name: 'create task' })

    await user.click(screen.getByRole('button', { name: 'Cancel' }))

    expect(voiceService.interpretVoiceCommand).toHaveBeenCalledTimes(1)
    expect(await screen.findByText('Cancelled. Nothing was changed.')).toBeInTheDocument()
  })

  it('asks for clarification instead of guessing missing detail', async () => {
    voiceService.interpretVoiceCommand.mockResolvedValue(body({
      command: { action: 'create_task', target: 'task', needsClarification: true, clarificationQuestion: 'What should the task be called?' },
      needsClarification: true,
      requiresConfirmation: false,
      result: null,
      language: 'en',
    }, 'What should the task be called?'))

    const user = userEvent.setup()
    renderPage()
    await submitCommand(user, 'Create a task')

    expect((await screen.findAllByText('What should the task be called?')).length).toBeGreaterThan(0)
    expect(screen.queryByRole('button', { name: 'Confirm' })).not.toBeInTheDocument()
  })

  it('labels a deletion as destructive and still requires confirmation', async () => {
    voiceService.interpretVoiceCommand.mockResolvedValue(previewBody({ action: 'delete_task', target: 'task', title: 'Study', dueDateTime: null, listName: null }))

    const user = userEvent.setup()
    renderPage()
    await submitCommand(user, 'Delete the task named Study')

    expect(await screen.findByText('Destructive')).toBeInTheDocument()
    expect(voiceService.interpretVoiceCommand.mock.calls[0][0].confirmed).toBeUndefined()
    expect(screen.getByRole('button', { name: 'Confirm' })).toBeInTheDocument()
  })

  it('refreshes the task schedule after a successful command', async () => {
    const refresh = vi.fn()
    window.addEventListener('tasks:refresh', refresh)
    voiceService.interpretVoiceCommand.mockResolvedValue(executedBody({ action: 'create_task', target: 'task', title: 'Study' }))

    const user = userEvent.setup()
    renderPage()
    await submitCommand(user)

    expect((await screen.findAllByText('Your task has been created.')).length).toBeGreaterThan(0)
    await waitFor(() => expect(refresh).toHaveBeenCalled())
    window.removeEventListener('tasks:refresh', refresh)
  })

  it('shows the detected transcript', async () => {
    const user = userEvent.setup()
    renderPage()
    await submitCommand(user)
    expect((await screen.findAllByText('Create a task named Study')).length).toBeGreaterThan(0)
  })

  it('reports an interpretation error without running anything', async () => {
    voiceService.interpretVoiceCommand.mockRejectedValue({ response: { data: { error: { message: 'The command could not be interpreted.' } } } })

    const user = userEvent.setup()
    renderPage()
    await submitCommand(user, 'do something odd')

    expect(await screen.findByText('The command could not be interpreted.')).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: 'Confirm' })).not.toBeInTheDocument()
  })

  it('ignores an empty manual command', async () => {
    renderPage()
    await userEvent.type(screen.getByLabelText('Manual voice command'), '   ')
    expect(screen.getByRole('button', { name: 'Send' })).toBeDisabled()
    expect(voiceService.interpretVoiceCommand).not.toHaveBeenCalled()
  })

  it('warns when speech recognition is unavailable in the browser', () => {
    renderPage()
    expect(screen.getByText('This browser cannot stream microphone speech. Use the text input below.')).toBeInTheDocument()
  })

  it('reports a denied microphone permission clearly', async () => {
    const denied = Object.assign(new Error('denied'), { name: 'NotAllowedError' })
    Object.defineProperty(navigator, 'mediaDevices', { value: { getUserMedia: vi.fn().mockRejectedValue(denied) }, configurable: true, writable: true })
    window.MediaRecorder = class {}

    const user = userEvent.setup()
    renderPage()
    await user.click(screen.getByRole('button', { name: /Record clip/ }))

    expect(await screen.findByText('Microphone access was denied. Allow microphone access for this site and try again.')).toBeInTheDocument()
    expect(screen.getByLabelText('Manual voice command')).toBeInTheDocument()
  })

  it('speaks the response in the detected language', async () => {
    voiceService.interpretVoiceCommand.mockResolvedValue(executedBody(
      { action: 'create_task', target: 'task', title: 'Study' },
      { language: 'hi' },
    ))

    const user = userEvent.setup()
    renderPage()
    await submitCommand(user)

    await waitFor(() => expect(speechService.speak).toHaveBeenCalledWith('Your task has been created.', 'hi', expect.any(Function)))
  })

  it('uses ElevenLabs audio when TTS is configured', async () => {
    voiceService.getVoiceServiceHealth.mockResolvedValue({ data: { status: 'ok', aiConfigured: true, ttsConfigured: true } })
    voiceService.interpretVoiceCommand.mockResolvedValue(executedBody({ action: 'create_task', target: 'task', title: 'Study' }))
    speechService.speakRemote.mockResolvedValue(true)

    const user = userEvent.setup()
    renderPage()
    await submitCommand(user)

    await waitFor(() => expect(speechService.speakRemote).toHaveBeenCalledWith('Your task has been created.', 'en', expect.any(Function)))
    expect(speechService.speak).not.toHaveBeenCalled()
  })

  it('falls back to the browser voice when ElevenLabs playback fails', async () => {
    voiceService.getVoiceServiceHealth.mockResolvedValue({ data: { status: 'ok', aiConfigured: true, ttsConfigured: true } })
    voiceService.interpretVoiceCommand.mockResolvedValue(executedBody({ action: 'create_task', target: 'task', title: 'Study' }))
    speechService.speakRemote.mockResolvedValue(false)

    const user = userEvent.setup()
    renderPage()
    await submitCommand(user)

    await waitFor(() => expect(speechService.speak).toHaveBeenCalledWith('Your task has been created.', 'en', expect.any(Function)))
  })

  it('clears the panel on demand', async () => {
    const user = userEvent.setup()
    renderPage()
    await submitCommand(user)
    await screen.findByRole('heading', { name: 'create task' })

    await user.click(screen.getByRole('button', { name: 'Clear chat' }))
    expect(screen.queryByRole('heading', { name: 'create task' })).not.toBeInTheDocument()
    expect(screen.getByText('Your words will appear here as you speak.')).toBeInTheDocument()
  })
})
