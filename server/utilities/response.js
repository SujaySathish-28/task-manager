const sendSuccess = (res, statusCode, data, message = 'Success') => res.status(statusCode).json({ success: true, data, error: null, message })

const createError = (message, statusCode = 400) => {
  const error = new Error(message)
  error.statusCode = statusCode
  return error
}

module.exports = { sendSuccess, createError }