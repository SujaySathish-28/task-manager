import { writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = join(dirname(fileURLToPath(import.meta.url)), '..')
const trim = (value) => (typeof value === 'string' ? value.trim().replace(/\/+$/, '') : '')
const isLocal = (value) => /^https?:\/\/(127\.0\.0\.1|localhost)(:|\/|$)/i.test(value)
const requireRemote = ['1', 'true', 'yes', 'on'].includes(String(process.env.TASKFLOW_REQUIRE_REMOTE || '').toLowerCase())

const config = {
  apiBaseUrl: trim(process.env.TASKFLOW_API_URL) || 'http://127.0.0.1:5000/api',
  voiceBaseUrl: trim(process.env.TASKFLOW_VOICE_URL) || 'http://127.0.0.1:8001',
  alarmBaseUrl: trim(process.env.TASKFLOW_ALARM_URL) || 'http://127.0.0.1:5001',
}

for (const [name, value] of Object.entries(config)) {
  try {
    const url = new URL(value)
    if (url.protocol !== 'http:' && url.protocol !== 'https:') throw new Error('unsupported protocol')
  } catch {
    console.error(`${name} must be a valid http(s) URL, received: ${value}`)
    process.exit(1)
  }
}

if (requireRemote) {
  const localKeys = Object.entries(config).filter(([, value]) => isLocal(value)).map(([key]) => key)
  if (localKeys.length) {
    console.error(`TASKFLOW_REQUIRE_REMOTE is set but these URLs still point at localhost: ${localKeys.join(', ')}`)
    process.exit(1)
  }
}

writeFileSync(join(root, 'config.json'), `${JSON.stringify(config, null, 2)}\n`)
console.log(`Wrote desktop config: ${JSON.stringify(config)}`)
