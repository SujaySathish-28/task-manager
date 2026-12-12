const mongoose = require('mongoose')

const getHealth = (req, res) => {
  const databaseReady = mongoose.connection.readyState === 1
  res.status(databaseReady ? 200 : 503).json({
    status: databaseReady ? 'ok' : 'unavailable',
    service: 'task-manager-api',
    database: databaseReady ? 'connected' : 'disconnected',
    timestamp: new Date().toISOString(),
  })
}

module.exports = { getHealth }