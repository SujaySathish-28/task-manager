const { test, before, after } = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const http = require('node:http')
const os = require('node:os')
const path = require('node:path')

const { createDesktopServer } = require('../electron/server')

const listen = (server) => new Promise((resolve) => {
  server.listen(0, '127.0.0.1', () => resolve(`http://127.0.0.1:${server.address().port}`))
})

const close = (server) => new Promise((resolve) => {
  server.close(() => resolve())
})

const readSetCookie = (response) => {
  if (typeof response.headers.getSetCookie === 'function') return response.headers.getSetCookie()[0] || ''
  return response.headers.get('set-cookie') || ''
}

let backend
let backendOrigin
let desktop
let desktopOrigin
let rendererDir
let seen = []

before(async () => {
  rendererDir = fs.mkdtempSync(path.join(os.tmpdir(), 'taskflow-desktop-'))
  fs.mkdirSync(path.join(rendererDir, 'assets'))
  fs.writeFileSync(path.join(rendererDir, 'index.html'), '<!doctype html><title>Taskflow</title>')
  fs.writeFileSync(path.join(rendererDir, 'assets', 'app.js'), 'console.log("taskflow")')
  fs.writeFileSync(path.join(rendererDir, 'voice-capture-worklet.js'), '// worklet')

  backend = http.createServer((req, res) => {
    seen.push({ url: req.url, headers: req.headers })
    if (req.url === '/api/auth/me') {
      res.writeHead(200, {
        'content-type': 'application/json',
        'set-cookie': 'tm_session=token; Path=/; HttpOnly; Secure; SameSite=None',
      })
      res.end(JSON.stringify({
        success: true,
        data: { user: { id: '1' } },
        cookie: req.headers.cookie || null,
        csrf: req.headers['x-csrf-token'] || null,
      }))
      return
    }
    if (req.url === '/health') {
      res.writeHead(200, { 'content-type': 'application/json' })
      res.end(JSON.stringify({ status: 'ok' }))
      return
    }
    if (req.url === '/api/settings') {
      res.writeHead(200, { 'content-type': 'application/json' })
      res.end(JSON.stringify({ settings: true }))
      return
    }
    res.writeHead(404, { 'content-type': 'application/json' })
    res.end('{}')
  })
  backendOrigin = await listen(backend)
  desktop = await createDesktopServer({
    rendererDir,
    apiBaseUrl: `${backendOrigin}/api`,
    voiceBaseUrl: backendOrigin,
    alarmBaseUrl: backendOrigin,
  })
  desktopOrigin = desktop.origin
})

after(async () => {
  await desktop.close()
  await close(backend)
  fs.rmSync(rendererDir, { recursive: true, force: true })
})

test('serves the SPA shell and static assets', async () => {
  const shell = await fetch(`${desktopOrigin}/tasks`, { headers: { accept: 'text/html' } })
  assert.equal(shell.status, 200)
  assert.match(await shell.text(), /Taskflow/)
  assert.match(shell.headers.get('content-security-policy') || '', /default-src 'self'/)

  const asset = await fetch(`${desktopOrigin}/assets/app.js`)
  assert.equal(asset.status, 200)
  assert.match(asset.headers.get('content-type') || '', /javascript/)

  const worklet = await fetch(`${desktopOrigin}/voice-capture-worklet.js`)
  assert.equal(worklet.status, 200)
  assert.match(worklet.headers.get('content-type') || '', /javascript/)

  const missing = await fetch(`${desktopOrigin}/assets/missing.js`)
  assert.equal(missing.status, 404)
})

test('proxies API requests, forwards auth headers, and sanitizes cookies', async () => {
  seen = []
  const response = await fetch(`${desktopOrigin}/api/auth/me`, {
    headers: { cookie: 'tm_session=token', 'x-csrf-token': 'csrf-token' },
  })
  assert.equal(response.status, 200)

  const payload = await response.json()
  assert.equal(payload.cookie, 'tm_session=token')
  assert.equal(payload.csrf, 'csrf-token')

  const setCookie = readSetCookie(response)
  assert.match(setCookie, /tm_session=token/)
  assert.doesNotMatch(setCookie, /Secure/i)
  assert.doesNotMatch(setCookie, /SameSite=None/i)
  assert.match(setCookie, /SameSite=Lax/i)

  const backendRequest = seen.find((entry) => entry.url === '/api/auth/me')
  assert.ok(backendRequest)
  assert.equal(backendRequest.headers.cookie, 'tm_session=token')
  assert.equal(backendRequest.headers['x-csrf-token'], 'csrf-token')
  assert.equal(backendRequest.headers.origin, undefined)
})

test('proxies voice and alarm prefixes to their service roots', async () => {
  seen = []
  const voice = await fetch(`${desktopOrigin}/voice-service/health`)
  assert.equal(voice.status, 200)
  assert.deepEqual(await voice.json(), { status: 'ok' })
  assert.ok(seen.some((entry) => entry.url === '/health'))

  seen = []
  const alarm = await fetch(`${desktopOrigin}/alarm-service/api/settings`)
  assert.equal(alarm.status, 200)
  assert.ok(seen.some((entry) => entry.url === '/api/settings'))
})

test('returns a JSON 502 when the backend is unreachable', async () => {
  const tempBackend = http.createServer((req, res) => {
    res.writeHead(200)
    res.end('{}')
  })
  const tempOrigin = await listen(tempBackend)
  const tempDesktop = await createDesktopServer({
    rendererDir,
    apiBaseUrl: `${tempOrigin}/api`,
    voiceBaseUrl: tempOrigin,
    alarmBaseUrl: tempOrigin,
  })

  await close(tempBackend)

  const response = await fetch(`${tempDesktop.origin}/api/health`)
  assert.equal(response.status, 502)
  const payload = await response.json()
  assert.equal(payload.success, false)
  assert.match(payload.error.message, /unreachable/i)

  await tempDesktop.close()
})
