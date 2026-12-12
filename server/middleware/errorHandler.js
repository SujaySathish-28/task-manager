const notFound = (req, res) => {
  res.status(404).json({ success: false, data: null, error: { message: `Route not found: ${req.method} ${req.originalUrl}` } })
}

const errorHandler = (err, req, res, next) => {
  if (res.headersSent) return next(err)
  if (err.type === 'entity.parse.failed' || err.type === 'entity.too.large') {
    return res.status(err.status === 413 ? 413 : 400).json({ success: false, data: null, error: { message: err.status === 413 ? 'Request body is too large.' : 'Request body is not valid JSON.' } })
  }
  const validationError = err.name === 'ValidationError' || err.name === 'CastError'
  const duplicateError = err.code === 11000
  const statusCode = err.statusCode || (validationError ? 422 : duplicateError ? 409 : res.statusCode >= 400 ? res.statusCode : 500)
  const internal = statusCode >= 500
  const message = duplicateError
    ? 'A record with that value already exists.'
    : internal && process.env.NODE_ENV === 'production'
      ? 'Internal server error'
      : err.message || 'Internal server error'
  res.status(statusCode).json({
    success: false,
    data: null,
    error: {
      message,
      ...(process.env.NODE_ENV !== 'production' && internal && { stack: err.stack }),
    },
  })
}

module.exports = { notFound, errorHandler }