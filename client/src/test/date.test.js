import { describe, expect, it } from 'vitest'
import { displayDateTime, localDateTimeToIso, toDateTimeLocal } from '../utilities/date'

describe('toDateTimeLocal', () => {
  it('formats a valid date for a datetime-local input', () => {
    expect(toDateTimeLocal('2026-10-11T09:30:00.000Z')).toMatch(/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}$/)
  })

  it('returns an empty string for missing or invalid values', () => {
    expect(toDateTimeLocal(null)).toBe('')
    expect(toDateTimeLocal(undefined)).toBe('')
    expect(toDateTimeLocal('')).toBe('')
    expect(toDateTimeLocal('not-a-date')).toBe('')
  })
})

describe('displayDateTime', () => {
  it('shows a helpful message when no deadline is set', () => {
    expect(displayDateTime(null)).toBe('No deadline set')
  })

  it('reports an invalid deadline instead of rendering NaN', () => {
    expect(displayDateTime('nonsense')).toBe('Invalid deadline')
  })

  it('formats a real deadline without throwing', () => {
    expect(displayDateTime('2026-10-11T09:30:00.000Z')).not.toMatch(/NaN|Invalid/)
  })
})

describe('localDateTimeToIso', () => {
  it('converts a local input value to the matching absolute instant', () => {
    const iso = localDateTimeToIso('2026-10-11T09:30')
    expect(iso).toBe(new Date(2026, 9, 11, 9, 30).toISOString())
  })

  it('returns null for missing or invalid values so the field can be cleared', () => {
    expect(localDateTimeToIso('')).toBeNull()
    expect(localDateTimeToIso(null)).toBeNull()
    expect(localDateTimeToIso('bad')).toBeNull()
  })
})