const fs = require('node:fs')
const path = require('node:path')

const DEFAULTS = Object.freeze({
  apiBaseUrl: 'http://127.0.0.1:5000/api',
  voiceBaseUrl: 'http://127.0.0.1:8001',
  alarmBaseUrl: 'http://127.0.0.1:5001',
})

const normalizeUrl = (value) => (typeof value === 'string' ? value.trim().replace(/\/+$/, '') : '')

const readJson = (file) => {
  try {
    return JSON.parse(fs.readFileSync(file, 'utf8'))
  } catch {
    return null
  }
}

const resolveConfig = (appPath = path.join(__dirname, '..')) => {
  const fileConfig = readJson(path.join(appPath, 'config.json')) || {}
  return {
    apiBaseUrl: normalizeUrl(process.env.TASKFLOW_API_URL) || normalizeUrl(fileConfig.apiBaseUrl) || DEFAULTS.apiBaseUrl,
    voiceBaseUrl: normalizeUrl(process.env.TASKFLOW_VOICE_URL) || normalizeUrl(fileConfig.voiceBaseUrl) || DEFAULTS.voiceBaseUrl,
    alarmBaseUrl: normalizeUrl(process.env.TASKFLOW_ALARM_URL) || normalizeUrl(fileConfig.alarmBaseUrl) || DEFAULTS.alarmBaseUrl,
  }
}

module.exports = { DEFAULTS, resolveConfig }
