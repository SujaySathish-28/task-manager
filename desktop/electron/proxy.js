const http = require('node:http')
const https = require('node:https')

const HOP_BY_HOP = new Set([
  'connection',
  'keep-alive',
  'proxy-authenticate',
  'proxy-authorization',
  'te',
  'trailer',
  'transfer-encoding',
  'upgrade',
])

const REQUEST_HEADERS = new Set([
  'accept',
  'accept-language',
  'accept-encoding',
  'content-type',
  'content-length',
  'cookie',
  'x-csrf-token',
  'user-agent',
  'range',
  'if-none-match',
  'if-modified-since',
  'cache-control',
])

const RESPONSE_HEADERS = new Set([
  'content-type',
  'content-length',
  'content-encoding',
  'content-disposition',
  'content-range',
  'accept-ranges',
  'cache-control',
  'etag',
  'last-modified',
  'set-cookie',
  'location',
])

const sanitizeSetCookie = (cookie) => {
  const parts = String(cookie).split(';').map((part) => part.trim()).filter(Boolean)
  const out = []
  let hasSameSite = false
  for (const part of parts) {
    const lower = part.toLowerCase()
    if (lower === 'secure' || lower.startsWith('domain=')) continue
    if (lower.startsWith('samesite=')) {
      if (!hasSameSite) {
        out.push('SameSite=Lax')
        hasSameSite = true
      }
      continue
    }
    out.push(part)
  }
  if (!hasSameSite) out.push('SameSite=Lax')
  return out.join('; ')
}

const buildTarget = (baseUrl, requestUrl, prefix) => {
  const base = new URL(baseUrl)
  if (base.protocol !== 'http:' && base.protocol !== 'https:') {
    throw new Error(`Unsupported backend protocol: ${base.protocol}`)
  }
  const rest = requestUrl.slice(prefix.length) || '/'
  const basePath = base.pathname.replace(/\/+$/, '')
  const targetPath = `${basePath}${rest.startsWith('/') ? rest : `/${rest}`}`
  return { base, targetPath }
}

const writeJsonError = (res, status, message) => {
  if (res.headersSent) {
    res.destroy()
    return
  }
  const body = JSON.stringify({ success: false, data: null, error: { message }, message })
  res.writeHead(status, {
    'content-type': 'application/json; charset=utf-8',
    'content-length': Buffer.byteLength(body),
    'cache-control': 'no-store',
  })
  res.end(body)
}

const proxyRequest = ({ req, res, baseUrl, prefix }) => {
  let target
  try {
    target = buildTarget(baseUrl, req.url || '/', prefix)
  } catch {
    writeJsonError(res, 502, 'The desktop app has an invalid server configuration.')
    return
  }

  const headers = {}
  for (const [name, value] of Object.entries(req.headers)) {
    const lower = name.toLowerCase()
    if (HOP_BY_HOP.has(lower) || !REQUEST_HEADERS.has(lower)) continue
    if (value !== undefined) headers[lower] = value
  }
  headers.host = target.base.host
  if (!headers['accept-encoding']) headers['accept-encoding'] = 'identity'

  const transport = target.base.protocol === 'https:' ? https : http
  const upstream = transport.request(
    {
      protocol: target.base.protocol,
      hostname: target.base.hostname,
      port: target.base.port || undefined,
      method: req.method,
      path: target.targetPath,
      headers,
      agent: false,
    },
    (upstreamRes) => {
      const responseHeaders = {}
      for (const [name, value] of Object.entries(upstreamRes.headers)) {
        const lower = name.toLowerCase()
        if (!RESPONSE_HEADERS.has(lower) || value === undefined) continue
        if (lower === 'set-cookie') {
          responseHeaders['set-cookie'] = (Array.isArray(value) ? value : [value]).map(sanitizeSetCookie)
        } else {
          responseHeaders[lower] = value
        }
      }
      res.writeHead(upstreamRes.statusCode || 502, responseHeaders)
      upstreamRes.pipe(res)
    },
  )

  upstream.setTimeout(120000, () => upstream.destroy(new Error('Upstream request timed out.')))
  upstream.on('error', () => writeJsonError(res, 502, 'The Taskflow server is unreachable. Check your connection and try again.'))
  req.on('aborted', () => upstream.destroy())
  req.pipe(upstream)
}

module.exports = { proxyRequest, sanitizeSetCookie, buildTarget }
