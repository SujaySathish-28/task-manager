const notFound = (req, res) => {
  res.status(404).json({ success: false, data: null, error: { message: `Route not found: ${req.method} ${req.originalUrl}` } })
}

const errorHandler = (err, req, res, next) => {
  const statusCode = err.statusCode || (res.statusCode >= 400 ? res.statusCode : 500)
  res.status(statusCode).json({
    success: false,
    data: null,
    error: {
      message: err.message || 'Internal server error',
      ...(process.env.NODE_ENV !== 'production' && { stack: err.stack }),
    },
  })
}

module.exports = { notFound, errorHandler }