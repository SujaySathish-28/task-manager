const isValidTimeZone = (timeZone) => {
  if (!timeZone || typeof timeZone !== 'string') return false
  try {
    new Intl.DateTimeFormat('en-US', { timeZone }).format()
    return true
  } catch {
    return false
  }
}

const supportedTimeZone = (timeZone) => isValidTimeZone(timeZone) ? timeZone : 'UTC'

const partsInZone = (date, timeZone) => Object.fromEntries(
  new Intl.DateTimeFormat('en-US', {
    timeZone,
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
    hour: '2-digit',
    minute: '2-digit',
    second: '2-digit',
    hour12: false,
  }).formatToParts(date)
    .filter(({ type }) => type !== 'literal')
    .map(({ type, value }) => [type, Number(value)]),
)

const offsetAt = (date, timeZone) => {
  const parts = partsInZone(date, timeZone)
  const represented = Date.UTC(parts.year, parts.month - 1, parts.day, parts.hour === 24 ? 0 : parts.hour, parts.minute, parts.second, date.getMilliseconds())
  return represented - date.getTime()
}

const zonedTimeToUtc = (year, month, day, hour, minute, timeZone) => {
  const guess = Date.UTC(year, month - 1, day, hour, minute)
  let offset = offsetAt(new Date(guess), timeZone)
  let result = guess - offset
  const adjustedOffset = offsetAt(new Date(result), timeZone)
  if (adjustedOffset !== offset) {
    offset = adjustedOffset
    result = guess - offset
  }
  return new Date(result)
}

const dayRangeForDate = (value, timeZone) => {
  const [year, month, day] = String(value).split('-').map(Number)
  const zone = supportedTimeZone(timeZone)
  return {
    start: zonedTimeToUtc(year, month, day, 0, 0, zone),
    end: new Date(zonedTimeToUtc(year, month, day + 1, 0, 0, zone).getTime() - 1),
  }
}

const localDayRange = (timeZone, now = new Date()) => {
  const zone = supportedTimeZone(timeZone)
  const today = partsInZone(now, zone)
  const next = new Date(Date.UTC(today.year, today.month - 1, today.day + 1))
  const tomorrow = partsInZone(next, 'UTC')
  return {
    start: zonedTimeToUtc(today.year, today.month, today.day, 0, 0, zone),
    end: zonedTimeToUtc(tomorrow.year, tomorrow.month, tomorrow.day, 0, 0, zone),
    timeZone: zone,
  }
}

module.exports = { dayRangeForDate, isValidTimeZone, localDayRange, supportedTimeZone, zonedTimeToUtc }
