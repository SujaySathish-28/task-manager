const assistantProfileService = require('../services/assistantProfileService')
const { validateAssistantProfileUpdate } = require('../utilities/assistantValidation')
const { sendSuccess } = require('../utilities/response')

const getProfile = async (req, res, next) => {
  try {
    const profile = await assistantProfileService.getProfile(req.user._id)
    return sendSuccess(res, 200, { profile: assistantProfileService.publicProfile(profile) })
  } catch (error) {
    return next(error)
  }
}

const updateProfile = async (req, res, next) => {
  try {
    const fields = validateAssistantProfileUpdate(req.body)
    const profile = await assistantProfileService.updateProfile(req.user._id, fields)
    return sendSuccess(res, 200, { profile: assistantProfileService.publicProfile(profile) }, 'Assistant settings updated.')
  } catch (error) {
    return next(error)
  }
}

module.exports = { getProfile, updateProfile }
