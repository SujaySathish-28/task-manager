const { executeOnce, interpretTranscript } = require('../services/voiceCommandService')
const { createError, sendSuccess } = require('../utilities/response')
const { isValidTimeZone } = require('../utilities/timezone')
const { validateVoiceCommand } = require('../utilities/voiceCommandValidation')

const command = async (req, res, next) => {
  try {
    const { transcript, command: submittedCommand, confirmed = false, commandId, timezone } = req.body || {}
    const normalizedTranscript = typeof transcript === 'string' ? transcript.trim() : ''
    if (typeof transcript !== 'string' && !submittedCommand) return next(createError('A transcript or structured command is required.', 422))
    if (normalizedTranscript.length > 2000) return next(createError('Transcript must be 2000 characters or fewer.', 422))
    if (!normalizedTranscript && !submittedCommand) return next(createError('A transcript or structured command is required.', 422))
    if (commandId !== undefined && (typeof commandId !== 'string' || !commandId.trim() || commandId.length > 100)) return next(createError('Invalid command ID.', 422))
    if (timezone !== undefined && timezone !== null && timezone !== '' && !isValidTimeZone(timezone)) return next(createError('Invalid timezone.', 422))
    const isPreviewRequest = !submittedCommand
    const parsedCommand = submittedCommand ? validateVoiceCommand(submittedCommand) : await interpretTranscript(normalizedTranscript, timezone)
    if (parsedCommand.needsClarification) return sendSuccess(res, 200, { command: parsedCommand, needsClarification: true, requiresConfirmation: false, result: null }, parsedCommand.clarificationQuestion || 'More information is required.')
    if (isPreviewRequest) return sendSuccess(res, 200, { command: parsedCommand, needsClarification: false, requiresConfirmation: true, result: null }, 'Please review and confirm this command.')
    const requiresConfirmation = parsedCommand.action.startsWith('delete_')
    if (requiresConfirmation && confirmed !== true) return sendSuccess(res, 200, { command: parsedCommand, needsClarification: false, requiresConfirmation: true, result: null }, 'Please confirm this deletion.')
    const result = await executeOnce(parsedCommand, req.user._id, confirmed === true, commandId?.trim() || undefined, timezone)
    if (result.clarification) return sendSuccess(res, 200, { command: parsedCommand, needsClarification: true, requiresConfirmation: false, result: null, clarification: result.clarification }, result.clarification.question)
    sendSuccess(res, 200, { command: parsedCommand, needsClarification: false, requiresConfirmation: false, result }, result.message)
  } catch (error) { next(error) }
}

module.exports = { command }