const fs = require('node:fs')
const http = require('node:http')
const path = require('node:path')

const { proxyRequest } = require('./proxy')

const CSP = [
  "default-src 'self'",
  "script-src 'self'",
  "style-src 'self' 'unsafe-inline' https://fonts.googleapis.com",
  "font-src 'self' data: https://fonts.gstatic.com",
  "img-src 'self' data: blob:",
  "media-src 'self' blob:",
  "connect-src 'self'",
  "worker-src 'self' blob:",
  "object-src 'none'",
  "base-uri 'none'",
  "form-action 'self'",
  "frame-ancestors 'none'",
].join('; ')

const MIME_TYPES = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.mjs': 'text/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.svg': 'image/svg+xml',
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.gif': 'image/gif',
  '.webp': 'image/webp',
  '.ico': 'image/x-icon',
  '.woff': 'font/woff',
  '.woff2': 'font/woff2',
  '.ttf': 'font/ttf',
  '.map': 'application/json; charset=utf-8',
  '.txt': 'text/plain; charset=utf-8',
  '.wasm': 'application/wasm',
  '.mp3': 'audio/mpeg',
  '.wav': 'audio/wav',
  '.webm': 'audio/webm',
  '.webmanifest': 'application/manifest+json',
}

const PROXY_ROUTES = [
  { prefix: '/api', key: 'apiBaseUrl' },
  { prefix: '/voice-service', key: 'voiceBaseUrl' },
  { prefix: '/alarm-service', key: 'alarmBaseUrl' },
]

const setSecurityHeaders = (res, isHtml) => {
  res.setHeader('X-Content-Type-Options', 'nosniff')
  res.setHeader('Referrer-Policy', 'no-referrer')
  res.setHeader('X-Frame-Options', 'DENY')
  if (isHtml) res.setHeader('Content-Security-Policy', CSP)
}

const sendNotFound = (res) => {
  const body = 'Not found'
  res.writeHead(404, {
    'content-type': 'text/plain; charset=utf-8',
    'content-length': Buffer.byteLength(body),
    'cache-control': 'no-store',
  })
  res.end(body)
}

const sendFile = (req, res, filePath) => {
  fs.readFile(filePath, (error, data) => {
    if (error) {
      sendNotFound(res)
      return
    }
    const extension = path.extname(filePath).toLowerCase()
    const isHtml = extension === '.html'
    setSecurityHeaders(res, isHtml)
    res.setHeader('Content-Type', MIME_TYPES[extension] || 'application/octet-stream')
    res.setHeader('Content-Length', data.length)
    res.setHeader('Cache-Control', isHtml ? 'no-cache' : 'public, max-age=3600')
    if (req.method === 'HEAD') {
      res.writeHead(200)
      res.end()
      return
    }
    res.writeHead(200)
    res.end(data)
  })
}

const serveStatic = (req, res, rendererDir) => {
  let requestPath
  try {
    requestPath = decodeURIComponent((req.url || '/').split('?')[0])
  } catch {
    sendNotFound(res)
    return
  }

  const root = path.resolve(rendererDir)
  const relative = requestPath === '/' ? 'index.html' : requestPath.replace(/^\/+/, '')
  const filePath = path.resolve(root, relative)
  if (!filePath.startsWith(`${root}${path.sep}`)) {
    sendNotFound(res)
    return
  }

  try {
    if (fs.statSync(filePath).isFile()) {
      sendFile(req, res, filePath)
      return
    }
  } catch {
    // Fall through to the SPA shell for navigation requests.
  }

  if ((req.headers.accept || '').includes('text/html')) {
    sendFile(req, res, path.join(root, 'index.html'))
    return
  }
  sendNotFound(res)
}

const createDesktopServer = ({ rendererDir, apiBaseUrl, voiceBaseUrl, alarmBaseUrl }) => new Promise((resolve, reject) => {
  const config = { apiBaseUrl, voiceBaseUrl, alarmBaseUrl }
  const server = http.createServer((req, res) => {
    const requestPath = (req.url || '/').split('?')[0]
    const route = PROXY_ROUTES.find(({ prefix }) => requestPath === prefix || requestPath.startsWith(`${prefix}/`))
    if (route) {
      proxyRequest({ req, res, baseUrl: config[route.key], prefix: route.prefix })
      return
    }
    if (req.method !== 'GET' && req.method !== 'HEAD') {
      const body = 'Method not allowed'
      res.writeHead(405, {
        'content-type': 'text/plain; charset=utf-8',
        'content-length': Buffer.byteLength(body),
        allow: 'GET, HEAD',
      })
      res.end(body)
      return
    }
    serveStatic(req, res, rendererDir)
  })

  server.once('error', reject)
  server.listen(0, '127.0.0.1', () => {
    const address = server.address()
    const origin = `http://127.0.0.1:${address.port}`
    resolve({
      server,
      origin,
      close: () => new Promise((done) => server.close(() => done())),
    })
  })
})

module.exports = { createDesktopServer, CSP, MIME_TYPES }
