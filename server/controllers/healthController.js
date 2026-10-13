const getHealth = (req, res) => {
  res.status(200).json({
    status: 'ok',
    service: 'task-manager-api',
    timestamp: new Date().toISOString(),
  })
}

module.exports = { getHealth }