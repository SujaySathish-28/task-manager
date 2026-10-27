import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { Link } from 'react-router-dom'
import { useSpeechRecognition } from '../hooks/useSpeechRecognition'
import { useVoiceRecorder } from '../hooks/useVoiceRecorder'
import { speak, speakRemote, speechSynthesisSupported, stopSpeaking } from '../services/speechService'
import { listTasks } from '../services/taskService'
import { listTodoLists } from '../services/todoService'
import { getVoiceServiceHealth, interpretVoiceAudio, interpretVoiceCommand } from '../services/voiceService'

const dateText = (value) => value ? new Intl.DateTimeFormat(undefined, { dateStyle: 'medium', timeStyle: 'short' }).format(new Date(value)) : 'Not set'
const dueText = (value) => value ? new Intl.DateTimeFormat(undefined, { month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' }).format(new Date(value)) : 'No deadline'
const statusTone = { Pending: 'bg-[#fff4df] text-[#a9631f]', 'In Progress': 'bg-[#e8eff9] text-[#476b9a]' }
const progressPercent = (progress) => progress?.total ? Math.round((progress.completed / progress.total) * 100) : 0
const makeCommandId = () => globalThis.crypto?.randomUUID?.() || `${Date.now()}-${Math.random()}`

function DashboardMetric({ value, label }) {
  return <div className="rounded-xl bg-[#f4f7f4] p-3"><p className="text-2xl font-bold text-[#175c45]">{value}</p><p className="mt-1 text-xs font-semibold text-[#718279]">{label}</p></div>
}

function VoiceDashboard({ tasks, lists, loading, error, onRetry }) {
  const pending = tasks.filter((task) => task.status === 'Pending').length
  const inProgress = tasks.filter((task) => task.status === 'In Progress').length
  const itemsLeft = lists.reduce((sum, list) => sum + Math.max((list.progress?.total || 0) - (list.progress?.completed || 0), 0), 0)
  const visibleTasks = tasks.slice(0, 5)
  return <section aria-labelledby="voice-dashboard-heading" className="mt-8 rounded-2xl border border-[#dce6de] bg-white p-5 shadow-sm sm:p-6">
    <div className="flex items-center justify-between gap-4">
      <div><p className="text-xs font-bold uppercase tracking-[0.16em] text-[#809389]">Your workspace</p><h2 id="voice-dashboard-heading" className="mt-1 text-lg font-bold">Still to do</h2></div>
      <button type="button" onClick={onRetry} disabled={loading} className="rounded-lg border border-[#cddbd0] px-3 py-2 text-xs font-bold text-[#64756b] disabled:opacity-40">{loading ? 'Loading…' : 'Refresh'}</button>
    </div>
    {loading ? <div className="mt-5 grid gap-4 md:grid-cols-2"><div className="h-48 animate-pulse rounded-xl bg-[#edf2ee]" /><div className="h-48 animate-pulse rounded-xl bg-[#edf2ee]" /></div> : error ? <div className="mt-5 rounded-xl bg-[#fff0f0] p-3 text-sm font-semibold text-[#a34242]"><p>{error}</p><button type="button" onClick={onRetry} className="mt-2 font-bold underline">Try again</button></div> : <>
      <div className="mt-5 grid grid-cols-3 gap-3"><DashboardMetric value={pending} label="Pending tasks" /><DashboardMetric value={inProgress} label="In progress" /><DashboardMetric value={itemsLeft} label="Checklist items left" /></div>
      <div className="mt-5 grid gap-5 lg:grid-cols-2">
        <div>
          <div className="flex items-center justify-between gap-3"><h3 className="text-sm font-bold">Tasks to complete</h3><Link to="/tasks" className="text-xs font-bold text-[#175c45]">All tasks -&gt;</Link></div>
          {visibleTasks.length ? <ul className="mt-2">{visibleTasks.map((task) => <li key={task._id}><Link to="/tasks" className="flex items-center justify-between gap-3 border-b border-[#edf2ee] py-2.5 last:border-0"><div className="min-w-0"><p className="truncate text-sm font-semibold">{task.title}</p><p className="mt-0.5 text-xs text-[#809389]">{dueText(task.dueDateTime)}</p></div><span className={`shrink-0 rounded-full px-2 py-0.5 text-[10px] font-bold ${statusTone[task.status] || 'bg-[#edf2ee] text-[#64756b]'}`}>{task.status}</span></Link></li>)}</ul> : <p className="mt-4 rounded-xl bg-[#e4f1e9] p-3 text-sm font-semibold text-[#175c45]">Everything is complete. Nice work.</p>}
          {tasks.length > visibleTasks.length && <Link to="/tasks" className="mt-2 inline-block text-xs font-bold text-[#175c45]">{tasks.length - visibleTasks.length} more tasks -&gt;</Link>}
        </div>
        <div>
          <div className="flex items-center justify-between gap-3"><h3 className="text-sm font-bold">To-Do lists</h3><Link to="/todo-lists" className="text-xs font-bold text-[#175c45]">All lists -&gt;</Link></div>
          {lists.length ? <ul className="mt-2">{lists.map((list) => <li key={list._id}><Link to={`/todo-lists/${list._id}`} className="block border-b border-[#edf2ee] py-2.5 last:border-0"><div className="flex justify-between gap-3 text-sm"><span className="truncate font-semibold">{list.name}</span><span className="shrink-0 text-xs font-bold text-[#809389]">{list.progress?.completed || 0}/{list.progress?.total || 0}</span></div><div className="mt-2 h-1.5 overflow-hidden rounded-full bg-[#edf2ee]"><div className="h-full rounded-full bg-[#5eaa7b]" style={{ width: `${progressPercent(list.progress)}%` }} /></div></Link></li>)}</ul> : <p className="mt-4 rounded-xl bg-[#f4f7f4] p-3 text-sm text-[#718279]">No To-Do lists yet. <Link to="/todo-lists" className="font-bold text-[#175c45]">Create one -&gt;</Link></p>}
        </div>
      </div>
    </>}
  </section>
}

function VoiceAssistant() {
  const [preview, setPreview] = useState(null)
  const [needsConfirmation, setNeedsConfirmation] = useState(false)
  const [clarification, setClarification] = useState('')
  const [processing, setProcessing] = useState(false)
  const [feedback, setFeedback] = useState('')
  const [result, setResult] = useState(null)
  const [requestId, setRequestId] = useState('')
  const [manualCommand, setManualCommand] = useState('')
  const [finalTranscript, setFinalTranscript] = useState('')
  const [synthesisAvailable] = useState(() => speechSynthesisSupported())
  const [recognitionLanguage] = useState(() => (typeof navigator !== 'undefined' && navigator.language) || 'en-US')
  const [aiConfigured, setAiConfigured] = useState(null)
  const [ttsConfigured, setTtsConfigured] = useState(null)
  const [dashboardTasks, setDashboardTasks] = useState([])
  const [dashboardLists, setDashboardLists] = useState([])
  const [dashboardLoading, setDashboardLoading] = useState(true)
  const [dashboardError, setDashboardError] = useState('')
  const conversationRef = useRef([])
  const requestQueueRef = useRef(Promise.resolve())
  const startListeningRef = useRef(null)
  const stopListeningRef = useRef(null)
  const resumeAfterResponseRef = useRef(false)

  const speakResponse = useCallback((message, resumeListening = false, language = recognitionLanguage) => {
    const finish = () => {
      if (resumeListening) startListeningRef.current?.()
    }
    const browserFallback = () => {
      if (!synthesisAvailable) {
        finish()
        return
      }
      speak(message, language || recognitionLanguage, finish)
    }
    if (ttsConfigured === false) {
      browserFallback()
      return
    }
    speakRemote(message, language || recognitionLanguage, finish)
      .then((played) => { if (!played) browserFallback() })
      .catch(browserFallback)
  }, [recognitionLanguage, synthesisAvailable, ttsConfigured])

  const applyResponse = useCallback((response, resumeAfterResponse, fallbackLanguage) => {
    const data = response.data.data || {}
    const reply = response.data.message || data.clarification?.question || data.command?.clarificationQuestion || 'Please clarify what you would like me to do.'
    setPreview(data.command || null)
    setNeedsConfirmation(Boolean(data.requiresConfirmation))
    setRequestId(makeCommandId())
    if (data.needsClarification) {
      setClarification(data.clarification?.question || data.command?.clarificationQuestion || reply)
      setFeedback(reply)
      conversationRef.current = [...conversationRef.current, { role: 'assistant', content: reply }].slice(-10)
      speakResponse(reply, resumeAfterResponse, data.language || fallbackLanguage)
    } else if (data.assistantResponse) {
      setFeedback(data.assistantResponse)
      conversationRef.current = [...conversationRef.current, { role: 'assistant', content: data.assistantResponse }].slice(-10)
      speakResponse(data.assistantResponse, resumeAfterResponse, data.language || fallbackLanguage)
    } else if (!data.command) {
      setClarification(reply)
      setFeedback(reply)
      conversationRef.current = [...conversationRef.current, { role: 'assistant', content: reply }].slice(-10)
      speakResponse(reply, resumeAfterResponse, data.language || fallbackLanguage)
    } else {
      setFeedback(reply)
      conversationRef.current = [...conversationRef.current, { role: 'assistant', content: reply }].slice(-10)
      if (data.result) window.dispatchEvent(new Event('tasks:refresh'))
      speakResponse(reply, resumeAfterResponse, data.language || fallbackLanguage)
    }
  }, [speakResponse])

  const processTranscript = useCallback((transcript, resumeAfterResponse = false) => {
    resumeAfterResponseRef.current = resumeAfterResponse
    if (resumeAfterResponse) stopListeningRef.current?.()
    requestQueueRef.current = requestQueueRef.current.then(async () => {
      setProcessing(true)
      setFeedback('')
      setResult(null)
      setClarification('')
      setPreview(null)
      setNeedsConfirmation(false)
      setFinalTranscript((previous) => `${previous} ${transcript}`.trim())
      const context = conversationRef.current.slice(-8)
      conversationRef.current = [...context, { role: 'user', content: transcript }].slice(-10)
      try {
        const response = await interpretVoiceCommand({ transcript, context, timezone: Intl.DateTimeFormat().resolvedOptions().timeZone, language: recognitionLanguage.split('-')[0] })
        applyResponse(response, resumeAfterResponse, recognitionLanguage)
      } catch (error) {
        const message = error.response?.data?.detail || error.response?.data?.error?.message || 'The voice service could not process that. Check that FastAPI is running.'
        setFeedback(message)
        conversationRef.current = [...conversationRef.current, { role: 'assistant', content: message }].slice(-10)
        speakResponse(message, resumeAfterResponse, recognitionLanguage)
      } finally {
        setProcessing(false)
      }
    })
    return requestQueueRef.current
  }, [applyResponse, recognitionLanguage, speakResponse])

  const processRecordedCommand = useCallback((blob) => {
    resumeAfterResponseRef.current = false
    stopListeningRef.current?.()
    requestQueueRef.current = requestQueueRef.current.then(async () => {
      setProcessing(true)
      setFeedback('Transcribing with ElevenLabs…')
      setResult(null)
      setClarification('')
      setPreview(null)
      setNeedsConfirmation(false)
      const context = conversationRef.current.slice(-8)
      try {
        const response = await interpretVoiceAudio(blob, { context, timezone: Intl.DateTimeFormat().resolvedOptions().timeZone, language: recognitionLanguage.split('-')[0] })
        const data = response.data.data || {}
        const detected = (data.transcript || response.data.transcript || '').trim()
        if (detected) {
          setFinalTranscript((previous) => `${previous} ${detected}`.trim())
          conversationRef.current = [...conversationRef.current, { role: 'user', content: detected }].slice(-10)
        }
        applyResponse(response, false, recognitionLanguage)
      } catch (error) {
        const message = error.response?.data?.detail || error.response?.data?.error?.message || error.message || 'Audio transcription failed.'
        setFeedback(message)
        speakResponse(message, false, recognitionLanguage)
      } finally {
        setProcessing(false)
      }
    })
    return requestQueueRef.current
  }, [applyResponse, recognitionLanguage, speakResponse])

  const onLiveFinalTranscript = useCallback((transcript) => processTranscript(transcript, true), [processTranscript])
  const { supported, listening, permission, interimTranscript, error, start, stop } = useSpeechRecognition({ onFinalTranscript: onLiveFinalTranscript, language: recognitionLanguage })
  useEffect(() => {
    startListeningRef.current = start
    stopListeningRef.current = stop
  }, [start, stop])
  const onFallbackRecording = useCallback((blob) => processRecordedCommand(blob), [processRecordedCommand])
  const { supported: recorderSupported, recording: recordingClip, start: startClip, stop: stopClip, error: recorderError } = useVoiceRecorder({ onRecordingComplete: onFallbackRecording })
  const transcript = [finalTranscript, interimTranscript].filter(Boolean).join(' ')
  const statusText = useMemo(() => ({
    'not-requested': 'Microphone permission not requested',
    requesting: 'Waiting for microphone permission. If no prompt appears, use site settings or type below.',
    granted: 'Microphone granted · listening continuously',
    denied: 'Microphone permission denied',
    unsupported: 'Live recognition unavailable · type below',
  }[permission]), [permission])

  useEffect(() => () => stopSpeaking(), [])
  useEffect(() => {
    let active = true
    getVoiceServiceHealth().then((response) => {
      if (active) {
        setAiConfigured(Boolean(response.data.aiConfigured))
        setTtsConfigured(Boolean(response.data.ttsConfigured))
      }
    }).catch(() => {
      if (active) {
        setAiConfigured(false)
        setTtsConfigured(false)
      }
    })
    return () => { active = false }
  }, [])

  const loadDashboard = useCallback(async () => {
    try {
      const [pendingResponse, inProgressResponse, listsResponse] = await Promise.all([
        listTasks({ status: 'Pending', limit: 100 }),
        listTasks({ status: 'In Progress', limit: 100 }),
        listTodoLists(),
      ])
      const tasks = [...pendingResponse.data.data.tasks, ...inProgressResponse.data.data.tasks]
      tasks.sort((first, second) => {
        if (!first.dueDateTime && !second.dueDateTime) return 0
        if (!first.dueDateTime) return 1
        if (!second.dueDateTime) return -1
        return new Date(first.dueDateTime) - new Date(second.dueDateTime)
      })
      setDashboardTasks(tasks)
      setDashboardLists(listsResponse.data.data.lists)
      setDashboardError('')
    } catch (requestError) {
      setDashboardError(requestError.response?.data?.error?.message || 'Your task overview could not be loaded.')
    } finally {
      setDashboardLoading(false)
    }
  }, [])

  useEffect(() => {
    // oxlint-disable-next-line react/set-state-in-effect -- fetching from the API is an external-system sync; state is only set after the await settles.
    loadDashboard()
    const refresh = () => { setDashboardLoading(true); loadDashboard() }
    window.addEventListener('tasks:refresh', refresh)
    return () => window.removeEventListener('tasks:refresh', refresh)
  }, [loadDashboard])

  const clearConversation = () => {
    stopSpeaking()
    setFinalTranscript('')
    setPreview(null)
    setNeedsConfirmation(false)
    setClarification('')
    setFeedback('')
    setResult(null)
    setRequestId('')
    conversationRef.current = []
  }

  const confirmPreview = async () => {
    if (!preview || !requestId || clarification || processing) return
    setProcessing(true)
    setFeedback('')
    try {
      const response = await interpretVoiceCommand({ command: preview, confirmed: true, commandId: requestId, timezone: Intl.DateTimeFormat().resolvedOptions().timeZone, language: recognitionLanguage.split('-')[0] })
      const data = response.data.data || {}
      if (data.needsClarification) {
        const question = data.clarification?.question || data.command?.clarificationQuestion || response.data.message || 'Please clarify that command.'
        setClarification(question)
        setFeedback(question)
        conversationRef.current = [...conversationRef.current, { role: 'assistant', content: question }].slice(-10)
        speakResponse(question, resumeAfterResponseRef.current, data.language || recognitionLanguage)
        return
      }
      const message = response.data.message || data.result?.message || 'The operation completed.'
      setResult(data.result)
      setNeedsConfirmation(false)
      setFeedback(message)
      conversationRef.current = [...conversationRef.current, { role: 'assistant', content: message }].slice(-10)
      window.dispatchEvent(new Event('tasks:refresh'))
      speakResponse(message, resumeAfterResponseRef.current, data.language || recognitionLanguage)
    } catch (error) {
      const message = error.response?.data?.detail || error.response?.data?.error?.message || 'The operation failed. No success was reported.'
      setFeedback(message)
      speakResponse(message, resumeAfterResponseRef.current, recognitionLanguage)
    } finally {
      setProcessing(false)
    }
  }

  const cancelPreview = () => {
    setPreview(null)
    setNeedsConfirmation(false)
    setClarification('')
    setFeedback('Cancelled. Nothing was changed.')
    conversationRef.current = [...conversationRef.current, { role: 'assistant', content: 'Cancelled. Nothing was changed.' }].slice(-10)
    speakResponse('Cancelled. Nothing was changed.', false, recognitionLanguage)
  }

  const submitManualCommand = (event) => {
    event.preventDefault()
    const command = manualCommand.trim()
    if (!command || processing) return
    setManualCommand('')
    processTranscript(command)
  }

  const command = preview
  return (
    <section className="mx-auto max-w-4xl px-5 py-8 sm:px-8 lg:px-10 lg:py-12">
      <header className="flex flex-col justify-between gap-5 sm:flex-row sm:items-end">
        <div>
          <p className="text-sm font-bold uppercase tracking-[0.16em] text-[#6d9180]">Live conversation · {recognitionLanguage}</p>
          <h1 className="mt-2 text-3xl font-bold tracking-tight sm:text-4xl">AI Voice Assistant</h1>
          <p className="mt-3 max-w-xl text-[#718279]">Talk naturally. I’ll listen continuously, respond to each phrase, and ask before changing your data.</p>
          {aiConfigured === false && <p role="status" className="mt-3 max-w-xl rounded-xl bg-[#fff4df] p-3 text-sm text-[#8a571e]">AI provider is not configured. Rule-based commands are available; add provider settings in voice-service/.env for broad natural-language understanding.</p>}
          {ttsConfigured === false && <p role="status" className="mt-3 max-w-xl rounded-xl bg-[#fff4df] p-3 text-sm text-[#8a571e]">ElevenLabs speech is unavailable; the browser voice will be used.</p>}
        </div>
        <Link to="/tasks" className="text-sm font-bold text-[#175c45]">Open tasks -&gt;</Link>
      </header>

      <VoiceDashboard tasks={dashboardTasks} lists={dashboardLists} loading={dashboardLoading} error={dashboardError} onRetry={() => { setDashboardLoading(true); setDashboardError(''); loadDashboard() }} />

      <div className="mt-8 grid gap-6 lg:grid-cols-[260px_1fr]">
        <aside className="rounded-2xl border border-[#dce6de] bg-white p-6 text-center shadow-sm">
          <button type="button" aria-label={listening ? 'Stop listening' : permission === 'requesting' ? 'Cancel microphone request' : 'Start live conversation'} onClick={listening || permission === 'requesting' ? stop : start} className={`mx-auto grid size-28 place-items-center rounded-full border-8 text-4xl transition focus:outline-none focus:ring-4 focus:ring-[#b8d9c3] ${listening ? 'border-[#f0b3a2] bg-[#fff0ec] text-[#b34e36] shadow-[0_0_0_12px_#fff6f3]' : 'border-[#cce4d3] bg-[#e4f1e9] text-[#175c45] hover:bg-[#d5ebdc]'}`}>
            {listening ? '■' : '●'}
          </button>
          <p className="mt-5 text-sm font-bold">{listening ? 'Listening live…' : permission === 'requesting' ? 'Requesting microphone…' : 'Start conversation'}</p>
          <p className="mt-2 text-xs leading-5 text-[#809389]">{statusText}</p>
          {!supported && <p role="alert" className="mt-4 rounded-xl bg-[#fff4df] p-3 text-xs font-semibold text-[#a9631f]">This browser cannot stream microphone speech. Use the text input below.</p>}
          {(error || recorderError) && <p role="alert" className="mt-4 rounded-xl bg-[#fff0f0] p-3 text-xs font-semibold text-[#a34242]">{error || recorderError}</p>}
          <div className="mt-6 flex justify-center gap-2">
            <button type="button" onClick={stop} disabled={!listening && permission !== 'requesting'} className="rounded-lg border border-[#cddbd0] px-3 py-2 text-xs font-bold text-[#64756b] disabled:opacity-40">Stop listening</button>
            <button type="button" onClick={stopSpeaking} disabled={!synthesisAvailable && ttsConfigured === false} className="rounded-lg border border-[#cddbd0] px-3 py-2 text-xs font-bold text-[#64756b] disabled:opacity-40">Stop voice</button>
          </div>
          {recorderSupported && <button type="button" onClick={recordingClip ? stopClip : async () => { if (listening) stop(); await startClip() }} disabled={processing} className="mt-4 w-full rounded-lg border border-[#cddbd0] px-3 py-2 text-xs font-bold text-[#64756b] disabled:opacity-40">{recordingClip ? 'Stop clip and send' : 'Record clip · ElevenLabs STT'}</button>}
        </aside>

        <div className="space-y-6">
          <form onSubmit={submitManualCommand} className="rounded-2xl border border-[#dce6de] bg-white p-5 shadow-sm">
            <label className="block text-sm font-bold">Talk or type naturally
              <input aria-label="Manual voice command" value={manualCommand} onChange={(event) => setManualCommand(event.target.value)} placeholder="For example: Move my Java study task to tomorrow evening" className="mt-2 w-full rounded-xl border border-[#cddbd0] px-4 py-3 font-normal outline-none focus:border-[#175c45]" />
            </label>
            <button type="submit" disabled={!manualCommand.trim() || processing} className="mt-3 rounded-xl bg-[#175c45] px-4 py-2.5 text-sm font-bold text-white disabled:opacity-50">Send</button>
          </form>

          <section className="rounded-2xl border border-[#dce6de] bg-white p-5 shadow-sm" aria-live="polite">
            <div className="flex items-center justify-between"><div><p className="text-xs font-bold uppercase tracking-[0.16em] text-[#809389]">Live transcript</p><p className="mt-1 min-h-6 text-sm text-[#42564a]">{transcript || 'Your words will appear here as you speak.'}</p></div><button type="button" onClick={clearConversation} disabled={!transcript && !command && !feedback} className="rounded-lg border border-[#cddbd0] px-3 py-2 text-xs font-bold text-[#64756b] disabled:opacity-40">Clear chat</button></div>
            {processing && <p className="mt-3 animate-pulse text-sm font-semibold text-[#476b9a]">Thinking…</p>}
            {feedback && <p role="status" className="mt-4 rounded-xl bg-[#e4f1e9] p-3 text-sm font-semibold text-[#175c45]">{feedback}</p>}
          </section>

          {command && <section className="rounded-2xl border border-[#dce6de] bg-white p-5 shadow-sm">
            <div className="flex items-start justify-between gap-4"><div><p className="text-xs font-bold uppercase tracking-[0.16em] text-[#809389]">Action preview</p><h2 className="mt-2 text-lg font-bold">{command.action.replaceAll('_', ' ')}</h2><p className="mt-2 text-sm leading-6 text-[#718279]">{command.target}{command.title && <> · <strong>{command.title}</strong></>}{command.listName && <> · List: <strong>{command.listName}</strong></>}{command.dueDateTime && <> · {dateText(command.dueDateTime)}</>}</p></div>{command.action.startsWith('delete_') && <span className="rounded-full bg-[#fff0f0] px-2.5 py-1 text-xs font-bold text-[#a34242]">Destructive</span>}</div>
            {clarification && <p role="alert" className="mt-4 rounded-xl bg-[#fff4df] p-3 text-sm font-semibold text-[#a9631f]">{clarification}</p>}
            {needsConfirmation && <div className="mt-5 flex gap-3"><button type="button" onClick={confirmPreview} disabled={processing} className="rounded-xl bg-[#175c45] px-4 py-2.5 text-sm font-bold text-white disabled:opacity-60">{processing ? 'Working…' : 'Confirm'}</button><button type="button" onClick={cancelPreview} disabled={processing} className="rounded-xl border border-[#cddbd0] px-4 py-2.5 text-sm font-bold text-[#64756b]">Cancel</button></div>}
            {result && <p className="mt-4 text-sm text-[#175c45]">{result.message || 'Completed.'}</p>}
          </section>}
        </div>
      </div>
    </section>
  )
}

export default VoiceAssistant
