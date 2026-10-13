import { useCallback, useEffect, useMemo, useState } from 'react'
import { Link } from 'react-router-dom'
import { useVoiceRecorder } from '../hooks/useVoiceRecorder'
import { speak, speechSynthesisSupported } from '../services/speechService'
import { interpretVoiceAudio, interpretVoiceCommand } from '../services/voiceService'

const dateText = (value) => value ? new Intl.DateTimeFormat(undefined, { dateStyle: 'medium', timeStyle: 'short' }).format(new Date(value)) : 'Not set'
const commandId = () => typeof crypto?.randomUUID === 'function' ? crypto.randomUUID() : `${Date.now()}-${Math.random()}`

function VoiceAssistant() {
  const [preview, setPreview] = useState(null)
  const [needsConfirmation, setNeedsConfirmation] = useState(false)
  const [clarification, setClarification] = useState('')
  const [processing, setProcessing] = useState(false)
  const [feedback, setFeedback] = useState('')
  const [result, setResult] = useState(null)
  const [requestId, setRequestId] = useState('')
  const [manualCommand, setManualCommand] = useState('')
  const [synthesisAvailable] = useState(speechSynthesisSupported)
  const [audioTranscript, setAudioTranscript] = useState('')

  const onFinalTranscript = useCallback(async (transcript) => {
    setProcessing(true)
    setFeedback('')
    setResult(null)
    setClarification('')
    speak(`I heard: ${transcript}.`)
    try {
      const response = await interpretVoiceCommand({ transcript, timezone: Intl.DateTimeFormat().resolvedOptions().timeZone })
      const data = response.data.data
      setPreview(data.command)
      setNeedsConfirmation(data.requiresConfirmation)
      setClarification(data.command.clarificationQuestion || data.clarification?.question || '')
      setRequestId(commandId())
    } catch (requestError) {
      const message = requestError.response?.data?.error?.message || 'The command could not be interpreted.'
      setFeedback(message)
      speak('I could not understand that command. Please try again.')
    } finally {
      setProcessing(false)
    }
  }, [])

  const onRecordingComplete = useCallback(async (blob) => {
    setProcessing(true)
    setFeedback('')
    setResult(null)
    try {
      const response = await interpretVoiceAudio(blob, { timezone: Intl.DateTimeFormat().resolvedOptions().timeZone })
      const data = response.data.data || {}
      setAudioTranscript(data.transcript || '')
      setPreview(data.command || null)
      setNeedsConfirmation(Boolean(data.requiresConfirmation))
      setClarification(data.clarificationQuestion || data.command?.clarificationQuestion || data.clarification?.question || '')
      setRequestId(commandId())
      if (data.transcript) speak(`I heard: ${data.transcript}.`)
    } catch (requestError) {
      const message = requestError.response?.data?.detail || requestError.response?.data?.error?.message || 'Audio could not be transcribed.'
      setFeedback(message)
      speak('I could not understand that recording. Please try again.')
    } finally {
      setProcessing(false)
    }
  }, [])

  const { supported, recording, permission, error: recorderError, start, stop } = useVoiceRecorder({ onRecordingComplete })
  const listening = recording
  const transcript = audioTranscript
  const statusText = useMemo(() => ({
    'not-requested': 'Microphone permission not requested',
    requesting: 'Approve the browser prompt, or use manual input below.',
    granted: 'Microphone permission granted',
    denied: 'Microphone permission denied',
  }[permission]), [permission])

  useEffect(() => () => window.speechSynthesis?.cancel(), [])

  const clearAll = () => {
    setAudioTranscript('')
    setPreview(null)
    setNeedsConfirmation(false)
    setClarification('')
    setFeedback('')
    setResult(null)
    setRequestId('')
  }

  const confirmPreview = async () => {
    if (!preview || !requestId || clarification) return
    setProcessing(true)
    setFeedback('')
    try {
      const response = await interpretVoiceCommand({ command: preview, confirmed: true, commandId: requestId, timezone: Intl.DateTimeFormat().resolvedOptions().timeZone })
      const data = response.data.data
      if (data.needsClarification) {
        setClarification(data.clarification?.question || data.command?.clarificationQuestion || 'Please clarify that command.')
        return
      }
      setResult(data.result)
      setNeedsConfirmation(false)
      setFeedback(response.data.message)
      speak(response.data.message)
    } catch (requestError) {
      const message = requestError.response?.data?.error?.message || 'The command could not be executed.'
      setFeedback(message)
      speak('The command failed. Please try again.')
    } finally {
      setProcessing(false)
    }
  }

  const cancelPreview = () => {
    setPreview(null)
    setNeedsConfirmation(false)
    setClarification('')
    setFeedback('Command cancelled.')
    speak('Command cancelled.')
  }

  const submitManualCommand = (event) => {
    event.preventDefault()
    const value = manualCommand.trim()
    if (!value || processing) return
    setManualCommand('')
    onFinalTranscript(value)
  }

  const error = recorderError
  return (
    <section className="mx-auto max-w-4xl px-5 py-8 sm:px-8 lg:px-10 lg:py-12">
      <div className="flex flex-col justify-between gap-5 sm:flex-row sm:items-end">
        <div>
          <p className="text-sm font-bold uppercase tracking-[0.16em] text-[#6d9180]">Hands-free workspace</p>
          <h1 className="mt-2 text-3xl font-bold tracking-tight sm:text-4xl">AI Voice Assistant</h1>
          <p className="mt-3 max-w-xl text-[#718279]">Speak a command, review the server interpretation, and confirm before it changes your data.</p>
        </div>
        <Link to="/tasks" className="text-sm font-bold text-[#175c45]">Open tasks -&gt;</Link>
      </div>

      <div className="mt-8 grid gap-6 lg:grid-cols-[280px_1fr]">
        <div className="rounded-2xl border border-[#dce6de] bg-white p-6 text-center shadow-sm">
          <button type="button" aria-label={listening ? 'Stop listening' : permission === 'requesting' ? 'Cancel microphone request' : 'Start listening'} onClick={listening || permission === 'requesting' ? stop : start} className={`mx-auto grid size-28 place-items-center rounded-full border-8 text-4xl transition focus:outline-none focus:ring-4 focus:ring-[#b8d9c3] ${listening ? 'border-[#f0b3a2] bg-[#fff0ec] text-[#b34e36] shadow-[0_0_0_12px_#fff6f3]' : 'border-[#cce4d3] bg-[#e4f1e9] text-[#175c45] hover:bg-[#d5ebdc]'}`}>
            {listening ? '■' : '●'}
          </button>
          <p className="mt-5 text-sm font-bold">{listening ? 'Listening...' : permission === 'requesting' ? 'Requesting access...' : 'Press to speak'}</p>
          <p className="mt-2 text-xs leading-5 text-[#809389]">{statusText}</p>
          {!supported && <p role="alert" className="mt-4 rounded-xl bg-[#fff4df] p-3 text-xs font-semibold text-[#a9631f]">Speech recognition is unavailable in this browser.</p>}
          {error && <p role="alert" className="mt-4 rounded-xl bg-[#fff0f0] p-3 text-xs font-semibold text-[#a34242]">{error}</p>}
          <div className="mt-6 flex justify-center gap-2">
            <button type="button" onClick={stop} disabled={!listening && permission !== 'requesting'} className="rounded-lg border border-[#cddbd0] px-3 py-2 text-xs font-bold text-[#64756b] disabled:opacity-40">Stop</button>
            <button type="button" onClick={clearAll} disabled={!transcript && !preview} className="rounded-lg border border-[#cddbd0] px-3 py-2 text-xs font-bold text-[#64756b] disabled:opacity-40">Clear</button>
          </div>
        </div>

        <div className="space-y-6">
          <form onSubmit={submitManualCommand} className="rounded-2xl border border-[#dce6de] bg-white p-6 shadow-sm">
            <label className="block text-sm font-bold">Type a command if microphone access is unavailable
              <input aria-label="Manual voice command" value={manualCommand} onChange={(event) => setManualCommand(event.target.value)} placeholder="Create a task named Study" className="mt-2 w-full rounded-xl border border-[#cddbd0] px-4 py-3 font-normal outline-none focus:border-[#175c45]" />
            </label>
            <button type="submit" disabled={!manualCommand.trim() || processing} className="mt-3 rounded-xl bg-[#175c45] px-4 py-2.5 text-sm font-bold text-white disabled:opacity-50">Interpret command</button>
          </form>

          <div className="rounded-2xl border border-[#dce6de] bg-white p-6 shadow-sm">
            <div className="flex items-center justify-between gap-3"><div><p className="text-xs font-bold uppercase tracking-[0.16em] text-[#809389]">Transcript</p><h2 className="mt-1 text-lg font-bold">What I heard</h2></div>{synthesisAvailable && <span className="text-xs font-semibold text-[#5e8c69]">Voice feedback ready</span>}</div>
            <p aria-live="polite" className="mt-5 min-h-14 rounded-xl bg-[#f4f7f4] p-4 text-sm leading-6 text-[#42564a]">{transcript || 'Your recognized speech will appear here.'}</p>
            {processing && <p className="mt-3 text-sm font-semibold text-[#476b9a]">Processing command...</p>}
          </div>

          <div className="rounded-2xl border border-[#dce6de] bg-white p-6 shadow-sm">
            <p className="text-xs font-bold uppercase tracking-[0.16em] text-[#809389]">Interpreted action</p>
            {preview ? <div className="mt-4">
              <div className="flex items-start justify-between gap-4"><div><h2 className="text-lg font-bold">{preview.action.replaceAll('_', ' ')}</h2><p className="mt-2 text-sm leading-6 text-[#718279]">Target: <strong>{preview.target}</strong>{preview.title && <> · <strong>{preview.title}</strong></>}{preview.listName && <> · List: <strong>{preview.listName}</strong></>}{preview.dueDateTime !== null && <> · Date: <strong>{dateText(preview.dueDateTime)}</strong></>}</p></div>{preview.action.startsWith('delete_') && <span className="rounded-full bg-[#fff0f0] px-2.5 py-1 text-xs font-bold text-[#a34242]">Destructive</span>}</div>
              {clarification && <p role="alert" className="mt-5 rounded-xl bg-[#fff4df] p-3 text-sm font-semibold text-[#a9631f]">{clarification}</p>}
              {!clarification && needsConfirmation && <div className="mt-5 flex flex-wrap gap-3"><button type="button" onClick={confirmPreview} disabled={processing} className="rounded-xl bg-[#175c45] px-4 py-2.5 text-sm font-bold text-white disabled:opacity-60">{processing ? 'Executing...' : 'Confirm and execute'}</button><button type="button" onClick={cancelPreview} disabled={processing} className="rounded-xl border border-[#cddbd0] px-4 py-2.5 text-sm font-bold text-[#64756b]">Cancel</button></div>}
            </div> : <p className="mt-4 text-sm leading-6 text-[#809389]">The server will return a structured action preview after a final transcript. Nothing runs from raw speech.</p>}
            {result && <div role="status" className="mt-5 rounded-xl bg-[#e4f1e9] p-3 text-sm font-semibold text-[#175c45]">{result.message || 'Command completed successfully.'}</div>}
            {feedback && <p role="status" className="mt-5 rounded-xl bg-[#e4f1e9] p-3 text-sm font-semibold text-[#175c45]">{feedback}</p>}
          </div>
        </div>
      </div>
    </section>
  )
}

export default VoiceAssistant
