import { beforeEach, describe, expect, it, vi } from 'vitest'
import api from '../services/api'

const clearCookies = () => { document.cookie = 'tm_csrf=; expires=Thu, 01 Jan 1970 00:00:00 GMT; path=/' }
const setCsrfCookie = (value) => { document.cookie = `tm_csrf=${value}; path=/` }

describe('api client', () => {
  beforeEach(() => {
    clearCookies()
  })

  it('sends credentials so the HttpOnly session cookie is included', () => {
    expect(api.defaults.withCredentials).toBe(true)
    expect(api.defaults.headers['Content-Type']).toBe('application/json')
  })

  it('reads credentials from an env base URL when provided', () => {
    expect(api.defaults.baseURL).toBeTruthy()
  })

  it('attaches the CSRF token on state-changing requests', async () => {
    setCsrfCookie('token-abc-123')
    const adapter = vi.fn(async (config) => ({ data: {}, status: 200, statusText: 'OK', headers: {}, config }))
    const response = await api.post('/tasks', { title: 'Test' }, { adapter })
    expect(response.status).toBe(200)
    expect(adapter.mock.calls[0][0].headers['X-CSRF-Token']).toBe('token-abc-123')
  })

  it('omits the CSRF header on safe requests', async () => {
    setCsrfCookie('token-abc-123')
    const adapter = vi.fn(async (config) => ({ data: {}, status: 200, statusText: 'OK', headers: {}, config }))
    await api.get('/tasks', { adapter })
    expect(adapter.mock.calls[0][0].headers['X-CSRF-Token']).toBeUndefined()
  })

  it('sends no CSRF header when the cookie is absent', async () => {
    const adapter = vi.fn(async (config) => ({ data: {}, status: 200, statusText: 'OK', headers: {}, config }))
    await api.delete('/account', { data: {}, adapter })
    expect(adapter.mock.calls[0][0].headers['X-CSRF-Token']).toBeUndefined()
  })
})

describe('account service', () => {
  let calls
  let adapter

  beforeEach(() => {
    calls = []
    setCsrfCookie('token-abc-123')
    adapter = vi.fn(async (config) => {
      calls.push({ method: config.method, url: config.url, data: config.data, csrf: config.headers['X-CSRF-Token'] })
      return { data: { success: true, data: {}, error: null, message: 'ok' }, status: 200, statusText: 'OK', headers: {}, config }
    })
    api.defaults.adapter = adapter
  })

  it('sends a PATCH carrying the CSRF header to the profile endpoint', async () => {
    const { updateProfileName } = await import('../services/accountService')
    await updateProfileName('Renamed')
    expect(calls[0]).toMatchObject({ method: 'patch', url: '/account/profile', data: '{"name":"Renamed"}', csrf: 'token-abc-123' })
  })

  it('sends the current password with an email change', async () => {
    const { updateEmail } = await import('../services/accountService')
    await updateEmail({ email: 'new@example.com', password: 'StrongPass123' })
    expect(calls[0]).toMatchObject({ method: 'patch', url: '/account/email', csrf: 'token-abc-123' })
    expect(JSON.parse(calls[0].data)).toEqual({ email: 'new@example.com', password: 'StrongPass123' })
  })

  it('sends the password change payload to the password endpoint', async () => {
    const { updatePassword } = await import('../services/accountService')
    await updatePassword({ currentPassword: 'OldPass123', newPassword: 'NewPass123', confirmPassword: 'NewPass123' })
    expect(calls[0]).toMatchObject({ method: 'patch', url: '/account/password' })
  })

  it('sends the confirmation payload in the DELETE body rather than the query string', async () => {
    const { deleteAccount } = await import('../services/accountService')
    await deleteAccount({ password: 'StrongPass123', confirm: 'DELETE' })
    expect(calls[0]).toMatchObject({ method: 'delete', url: '/account', csrf: 'token-abc-123' })
    expect(JSON.parse(calls[0].data)).toEqual({ password: 'StrongPass123', confirm: 'DELETE' })
  })
})