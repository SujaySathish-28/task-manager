import { useCallback, useEffect, useRef, useState } from 'react'
import { useConversationAudio } from '../hooks/useConversationAudio'
import { speak, speakRemote, speechSynthesisSupported, stopSpeaking } from '../services/speechService'
import { chatWithAssistant, chatWithAssistantAudio, confirmAssistantAction, getVoiceServiceHealth } from '../services/voiceService'

const makeId = () => globalThis.crypto?.randomUUID?.() || `${Date.now()}-${Math.random()}`
const replyLanguage = () => (typeof navigator !== 'undefined' && navigator.language ? navigator.language.split('-')[0] : 'en')
const timeZone = () => Intl.DateTimeFormat().resolvedOptions().timeZone
const SUGGESTIONS = ["What's pending today?", 'Create a task for tomorrow at 5pm', 'Summarize my To-Do lists']

const describeError = (error) => error?.response?.data?.detail
  || error?.response?.data?.error?.message
  || error?.message
  || 'The assistant could not respond. Check that the voice service is running.'

function Message({ message }) {
  const isUser = message.role === 'user'
  return (
    <div className={`flex ${isUser ? 'justify-end' : 'justify-start'}`}>
      <div className={`max-w-[85%] rounded-2xl px-4 py-3 text-sm leading-6 ${isUser ? 'bg-[#175c45] text-white' : 'bg-[#f0f5f1] text-[#263c32]'}`}>
        <p className="whitespace-pre-wrap">{message.content}</p>
      </div>
    </div>
  )
}

function VoiceAssistant() {
  const [messages, setMessages] = useState([])
  const [draft, setDraft] = useState('')
  const [pending, setPending] = useState(null)
  const [sending, setSending] = useState(false)
  const [error, setError] = useState('')
  const [health, setHealth] = useState(null)
  const [muted, setMuted] = useState(false)
  const [busyLabel, setBusyLabel] = useState('')
  const [handsFree, setHandsFree] = useState(false)
  const [conversationState, setConversationState] = useState('idle')
  const messagesRef = useRef([])
  const languageRef = useRef(replyLanguage())
  const mutedRef = useRef(false)
  const pendingRef = useRef(null)
  const sendingRef = useRef(false)
  const healthRef = useRef(null)
  const handsFreeRef = useRef(false)
  const speakingRef = useRef(false)
  const hearingRef = useRef(false)
  const turnRef = useRef(0)
  const utteranceRef = useRef(null)
  const speechStartRef = useRef(null)
  const speechCanceledRef = useRef(null)

  const {
    supported,
    active: audioActive,
    starting,
    permission,
    error: audioError,
    level,
    start: startAudio,
    stop: stopAudio,
    pause: pauseAudio,
    resume: resumeAudio,
    setAssistantSpeaking,
  } = useConversationAudio({
    onUtterance: (blob) => utteranceRef.current?.(blob),
    onSpeechStart: () => speechStartRef.current?.(),
    onSpeechCanceled: () => speechCanceledRef.current?.(),
  })

  const remember = useCallback((next) => {
    messagesRef.current = next
    setMessages(next)
  }, [])

  const history = useCallback(() => messagesRef.current
    .filter((message) => (message.role === 'user' || message.role === 'assistant') && message.content)
    .slice(-12)
    .map(({ role, content }) => ({ role, content })), [])

  const beginTurn = useCallback(() => {
    turnRef.current += 1
    return turnRef.current
  }, [])

  const updateSending = useCallback((value) => {
    sendingRef.current = value
    setSending(value)
  }, [])

  const updatePending = useCallback((value) => {
    pendingRef.current = value
    setPending(value)
  }, [])

  const speakReply = useCallback((text, language) => {
    if (!text || mutedRef.current) return Promise.resolve('muted')
    const spokenLanguage = language || replyLanguage()
    const browserFallback = () => new Promise((resolve) => {
      if (!speechSynthesisSupported()) {
        resolve('unsupported')
        return
      }
      const started = speak(text, spokenLanguage, () => resolve('played'))
      if (!started) resolve('failed')
    })
    speakingRef.current = true
    setAssistantSpeaking(true)
    const finished = (result) => {
      speakingRef.current = false
      setAssistantSpeaking(false)
      return result
    }
    if (healthRef.current?.ttsConfigured === false) {
      return browserFallback().then(finished)
    }
    return speakRemote(text, spokenLanguage)
      .then((result) => (result === 'failed' ? browserFallback() : result))
      .catch(browserFallback)
      .then(finished)
  }, [setAssistantSpeaking])

  const resumeForTurn = useCallback((turn) => {
    if (turn !== turnRef.current) return
    if (!handsFreeRef.current) {
      setConversationState('idle')
      return
    }
    if (hearingRef.current) {
      setConversationState('hearing')
      return
    }
    if (pendingRef.current) {
      setConversationState('paused')
      return
    }
    setConversationState('listening')
  }, [])

  const failConversation = useCallback((requestError) => {
    turnRef.current += 1
    hearingRef.current = false
    handsFreeRef.current = false
    setHandsFree(false)
    setConversationState('idle')
    setBusyLabel('')
    setError(describeError(requestError))
    stopAudio()
    stopSpeaking()
  }, [stopAudio])

  const applyReply = useCallback(async (data, turn) => {
    if (data.actions?.some((action) => action.status === 'completed')) window.dispatchEvent(new Event('tasks:refresh'))
    if (turn !== turnRef.current) return
    const reply = data.reply || data.message || 'I completed that.'
    languageRef.current = data.language || languageRef.current
    remember([...messagesRef.current, { id: makeId(), role: 'assistant', content: reply }])
    updatePending(data.pendingConfirmation || null)
    if (!mutedRef.current) {
      setConversationState('speaking')
    }
    await speakReply(reply, data.language)
  }, [remember, speakReply, updatePending])

  const handleSpeechStart = useCallback(() => {
    if (!handsFreeRef.current || pendingRef.current) return
    if (sendingRef.current && !speakingRef.current) return
    hearingRef.current = true
    setConversationState('hearing')
    if (speakingRef.current) stopSpeaking()
  }, [])

  const handleSpeechCanceled = useCallback(() => {
    hearingRef.current = false
    if (!handsFreeRef.current) return
    if (!sendingRef.current && !pendingRef.current) setConversationState('listening')
  }, [])

  const applyAudioReply = useCallback(async (blob) => {
    if (!handsFreeRef.current || sendingRef.current || pendingRef.current) return
    hearingRef.current = false
    const turn = beginTurn()
    stopSpeaking()
    setError('')
    updateSending(true)
    setBusyLabel('Transcribing and thinking…')
    setConversationState('thinking')
    const prior = history()
    try {
      const response = await chatWithAssistantAudio(blob, {
        history: prior,
        timezone: timeZone(),
        language: replyLanguage(),
      })
      const data = response.data?.data || {}
      const transcript = String(data.transcript || '').trim()
      if (transcript && turn === turnRef.current) remember([...messagesRef.current, { id: makeId(), role: 'user', content: transcript }])
      await applyReply(data, turn)
    } catch (requestError) {
      if (turn === turnRef.current) failConversation(requestError)
    } finally {
      updateSending(false)
      setBusyLabel('')
      resumeForTurn(turn)
    }
  }, [applyReply, beginTurn, failConversation, history, remember, resumeForTurn, updateSending])

  const sendText = useCallback(async (raw) => {
    const transcript = String(raw || '').trim()
    if (!transcript || sendingRef.current || pendingRef.current) return
    hearingRef.current = false
    const turn = beginTurn()
    stopSpeaking()
    setDraft('')
    setError('')
    updateSending(true)
    setBusyLabel('Thinking…')
    setConversationState('thinking')
    const prior = history()
    remember([...messagesRef.current, { id: makeId(), role: 'user', content: transcript }])
    try {
      const response = await chatWithAssistant({
        transcript,
        history: prior,
        timezone: timeZone(),
        language: replyLanguage(),
      })
      await applyReply(response.data?.data || {}, turn)
    } catch (requestError) {
      if (turn === turnRef.current) failConversation(requestError)
    } finally {
      updateSending(false)
      setBusyLabel('')
      resumeForTurn(turn)
    }
  }, [applyReply, beginTurn, failConversation, history, remember, resumeForTurn, updateSending])

  const confirmPending = async () => {
    const current = pendingRef.current
    if (!current || sendingRef.current) return
    hearingRef.current = false
    const turn = beginTurn()
    setError('')
    updateSending(true)
    setBusyLabel('Working…')
    try {
      const response = await confirmAssistantAction(current.id)
      const data = response.data?.data || {}
      const reply = data.reply || response.data?.message || 'Done.'
      if (pendingRef.current?.id === current.id) updatePending(null)
      window.dispatchEvent(new Event('tasks:refresh'))
      if (turn !== turnRef.current) return
      remember([...messagesRef.current, { id: makeId(), role: 'assistant', content: reply }])
      setConversationState('speaking')
      await speakReply(reply, languageRef.current)
    } catch (requestError) {
      if (requestError?.response?.status === 404 && pendingRef.current?.id === current.id) updatePending(null)
      if (turn === turnRef.current) failConversation(requestError)
    } finally {
      updateSending(false)
      setBusyLabel('')
      resumeForTurn(turn)
    }
  }

  const cancelPending = async () => {
    if (!pendingRef.current) return
    hearingRef.current = false
    const turn = beginTurn()
    updatePending(null)
    setError('')
    remember([...messagesRef.current, { id: makeId(), role: 'assistant', content: 'Cancelled. Nothing was changed.' }])
    setConversationState('speaking')
    await speakReply('Cancelled. Nothing was changed.', languageRef.current)
    setBusyLabel('')
    resumeForTurn(turn)
  }

  const startConversation = async () => {
    if (!supported || muted || pendingRef.current || sendingRef.current || starting) return
    beginTurn()
    hearingRef.current = false
    setError('')
    setBusyLabel('')
    const started = await startAudio()
    if (!started) return
    handsFreeRef.current = true
    setHandsFree(true)
    setConversationState('listening')
  }

  const stopConversation = () => {
    turnRef.current += 1
    hearingRef.current = false
    handsFreeRef.current = false
    setHandsFree(false)
    setConversationState('idle')
    setBusyLabel('')
    stopAudio()
    stopSpeaking()
  }

  const toggleMute = () => {
    const next = !muted
    mutedRef.current = next
    setMuted(next)
    if (next) stopConversation()
  }

  const clearConversation = () => {
    stopConversation()
    remember([])
    updatePending(null)
    setError('')
    setDraft('')
  }

  const submit = (event) => {
    event.preventDefault()
    sendText(draft)
  }

  useEffect(() => {
    utteranceRef.current = applyAudioReply
    speechStartRef.current = handleSpeechStart
    speechCanceledRef.current = handleSpeechCanceled
  }, [applyAudioReply, handleSpeechCanceled, handleSpeechStart])

  useEffect(() => {
    if (!handsFree) return
    if (pending) pauseAudio()
    else resumeAudio()
  }, [handsFree, pauseAudio, pending, resumeAudio])

  useEffect(() => {
    let active = true
    getVoiceServiceHealth()
      .then((response) => {
        if (!active) return
        healthRef.current = response.data
        setHealth(response.data)
      })
      .catch(() => {
        if (!active) return
        healthRef.current = { status: 'offline' }
        setHealth({ status: 'offline' })
      })
    return () => {
      active = false
      stopSpeaking()
    }
  }, [])

  const voiceStatus = !supported
    ? 'Audio recording is not supported in this browser. Type instead.'
    : starting
      ? 'Starting the microphone…'
      : handsFree
        ? pending
          ? 'Listening paused. Confirm or cancel the pending action.'
          : conversationState === 'hearing'
            ? 'Hearing you…'
            : conversationState === 'thinking'
              ? busyLabel || 'Thinking…'
              : conversationState === 'speaking'
                ? 'Speaking — start talking to interrupt.'
                : 'Listening… speak naturally, then pause.'
        : conversationState === 'speaking'
          ? 'Speaking…'
          : 'Press Start conversation and speak naturally. No record or send button needed.'

  return (
    <section className="mx-auto flex min-h-[calc(100vh-5rem)] max-w-4xl flex-col px-5 py-8 sm:px-8 lg:px-10 lg:py-12">
      <header className="flex flex-col justify-between gap-5 sm:flex-row sm:items-end">
        <div>
          <p className="text-sm font-bold uppercase tracking-[0.16em] text-[#6d9180]">Conversational workspace</p>
          <h1 className="mt-2 text-3xl font-bold tracking-tight sm:text-4xl">AI Assistant</h1>
          <p className="mt-3 max-w-xl text-[#718279]">Start once, then just talk. I listen continuously, answer automatically, and you can speak at any time to interrupt me. Destructive changes still need your confirmation.</p>
        </div>
        <button type="button" onClick={clearConversation} disabled={!messages.length && !pending} className="w-fit rounded-xl border border-[#cddbd0] px-4 py-2.5 text-sm font-bold text-[#64756b] disabled:opacity-40">Clear chat</button>
      </header>

      {health?.status === 'offline' && <p role="status" className="mt-5 rounded-xl bg-[#fff4df] p-3 text-sm text-[#8a571e]">The voice service is offline. Start FastAPI on port 8001 to chat.</p>}
      {health && health.status !== 'offline' && health.assistantConfigured === false && <p role="status" className="mt-5 rounded-xl bg-[#fff4df] p-3 text-sm text-[#8a571e]">The AI provider is not configured. Add LLM_API_KEY and ELEVENLABS_API_KEY to voice-service/.env.</p>}
      {health && health.status !== 'offline' && health.assistantConfigured !== false && health.ttsConfigured === false && <p role="status" className="mt-5 rounded-xl bg-[#fff4df] p-3 text-sm text-[#8a571e]">ElevenLabs speech is unavailable; your browser voice will be used.</p>}

      <div className="mt-6 flex flex-1 flex-col overflow-hidden rounded-2xl border border-[#dce6de] bg-white shadow-sm">
        <div className="flex flex-wrap items-center justify-between gap-3 border-b border-[#edf2ee] px-5 py-4">
          <div>
            <p className="text-sm font-bold">Conversation</p>
            <p className="mt-0.5 text-xs text-[#809389]">{handsFree ? (pending ? 'Confirmation required' : 'Hands-free conversation is on') : messages.length ? `${messages.length} message${messages.length === 1 ? '' : 's'}` : 'Start once, then talk naturally'}</p>
          </div>
          <div className="flex flex-wrap gap-2">
            <button type="button" aria-pressed={handsFree} onClick={handsFree ? stopConversation : startConversation} disabled={!handsFree && (!supported || muted || Boolean(pending) || sending || starting)} className={`rounded-lg border px-3 py-2 text-xs font-bold disabled:opacity-40 ${handsFree ? 'border-[#175c45] bg-[#175c45] text-white' : 'border-[#175c45] bg-[#175c45] text-white'}`}>{handsFree ? 'Stop conversation' : starting ? 'Starting…' : 'Start conversation'}</button>
            <button type="button" aria-pressed={muted} onClick={toggleMute} className="rounded-lg border border-[#cddbd0] px-3 py-2 text-xs font-bold text-[#64756b]">{muted ? 'Unmute voice' : 'Mute voice'}</button>
            <button type="button" onClick={stopSpeaking} className="rounded-lg border border-[#cddbd0] px-3 py-2 text-xs font-bold text-[#64756b]">Stop voice</button>
          </div>
        </div>

        <div className="flex-1 space-y-4 overflow-y-auto px-5 py-6" aria-live="polite">
          {!messages.length && !pending && (
            <div className="mx-auto max-w-lg py-8 text-center">
              <h2 className="text-lg font-bold">How can I help?</h2>
              <p className="mt-2 text-sm leading-6 text-[#718279]">Press Start conversation once, then speak. You can also type below.</p>
              <div className="mt-5 flex flex-wrap justify-center gap-2">
                {SUGGESTIONS.map((suggestion) => <button key={suggestion} type="button" onClick={() => sendText(suggestion)} disabled={sending} className="rounded-full bg-[#e4f1e9] px-3 py-2 text-xs font-bold text-[#175c45] disabled:opacity-50">{suggestion}</button>)}
              </div>
            </div>
          )}
          {messages.map((message) => <Message key={message.id} message={message} />)}
          {pending && (
            <div role="group" aria-label="Confirmation required" className="rounded-2xl border border-[#f0c9bd] bg-[#fff6f3] p-4">
              <p className="text-xs font-bold uppercase tracking-[0.16em] text-[#b34e36]">Confirmation required</p>
              <p className="mt-2 text-sm font-semibold text-[#5c382f]">{pending.description}</p>
              <p className="mt-1 text-xs text-[#8a6256]">This change cannot be undone.</p>
              <div className="mt-4 flex gap-3">
                <button type="button" onClick={confirmPending} disabled={sending} className="rounded-xl bg-[#175c45] px-4 py-2.5 text-sm font-bold text-white disabled:opacity-60">Confirm</button>
                <button type="button" onClick={cancelPending} disabled={sending} className="rounded-xl border border-[#cddbd0] px-4 py-2.5 text-sm font-bold text-[#64756b]">Cancel</button>
              </div>
            </div>
          )}
          {sending && <p role="status" className="animate-pulse text-sm font-semibold text-[#476b9a]">{busyLabel || 'Thinking…'}</p>}
        </div>

        <div className="border-t border-[#edf2ee] px-5 py-4">
          {error && <p role="alert" className="mb-3 rounded-xl bg-[#fff0f0] p-3 text-sm font-semibold text-[#a34242]">{error}</p>}
          {audioError && <p role="alert" className="mb-3 rounded-xl bg-[#fff0f0] p-3 text-sm font-semibold text-[#a34242]">{audioError}</p>}
          <form onSubmit={submit}>
            <label htmlFor="assistant-message" className="sr-only">Message</label>
            <div className="flex gap-2">
              <input id="assistant-message" value={draft} onChange={(event) => setDraft(event.target.value)} placeholder={pending ? 'Confirm or cancel the pending action first…' : 'Type a message…'} disabled={Boolean(pending)} className="min-w-0 flex-1 rounded-xl border border-[#cddbd0] px-4 py-3 outline-none focus:border-[#175c45] disabled:bg-[#f4f7f4]" />
              <button type="submit" disabled={!draft.trim() || sending || Boolean(pending)} className="rounded-xl bg-[#175c45] px-4 py-3 text-sm font-bold text-white disabled:opacity-50">Send</button>
            </div>
          </form>
          <div className="mt-3 flex flex-wrap items-center gap-3">
            {handsFree && audioActive && (
              <div role="progressbar" aria-label="Microphone level" aria-valuemin="0" aria-valuemax="100" aria-valuenow={Math.round(level * 100)} className="h-2 w-32 overflow-hidden rounded-full bg-[#e4ebe6]">
                <div className="h-full rounded-full bg-[#3f8c6d] transition-[width] duration-100" style={{ width: `${Math.max(2, Math.round(level * 100))}%` }} />
              </div>
            )}
            <p aria-live="polite" className="text-xs text-[#809389]">{voiceStatus}</p>
          </div>
          {permission === 'denied' && !audioError && <p role="alert" className="mt-3 rounded-xl bg-[#fff0f0] p-3 text-xs font-semibold text-[#a34242]">Microphone access was denied. Allow microphone access for this site and try again.</p>}
        </div>
      </div>
    </section>
  )
}

export default VoiceAssistant
