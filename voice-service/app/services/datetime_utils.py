"""Natural-language date and time parsing.

Resolves relative expressions such as ``today at 9 PM``, ``tomorrow``,
``next Monday at 6``, ``in two hours`` and ``this evening`` into an absolute ISO
8601 timestamp in the caller's timezone.  The parser is deliberately explicit
about ambiguity: when only a date is supplied it asks for a time, and vice versa
where guessing would be unsafe.

All calculations are anchored to the current time in the supplied IANA timezone;
nothing is hardcoded to a particular calendar day.  ``Asia/Kolkata`` is used only
as a fallback when the caller provides no timezone.
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from datetime import datetime, timedelta
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

DEFAULT_TIMEZONE = "Asia/Kolkata"

_WEEKDAYS = {
    "monday": 0,
    "tuesday": 1,
    "wednesday": 2,
    "thursday": 3,
    "friday": 4,
    "saturday": 5,
    "sunday": 6,
}

# Named parts of day -> (hour, minute).  Used when the user says "this evening".
_PART_OF_DAY = {
    "morning": (9, 0),
    "afternoon": (15, 0),
    "evening": (18, 0),
    "night": (21, 0),
    "noon": (12, 0),
    "midnight": (0, 0),
}


@dataclass(slots=True)
class ParsedDateTime:
    """Outcome of parsing a natural-language date/time phrase."""

    due_at: str | None = None
    clarification: str | None = None
    matched: bool = False

    @property
    def has_date(self) -> bool:
        return self.due_at is not None


def resolve_timezone(name: str | None) -> ZoneInfo:
    """Return a usable timezone, falling back to the default when unknown."""
    candidate = (name or "").strip() or DEFAULT_TIMEZONE
    try:
        return ZoneInfo(candidate)
    except (ZoneInfoNotFoundError, ValueError):
        return ZoneInfo(DEFAULT_TIMEZONE)


def _now(tz: ZoneInfo, now: datetime | None = None) -> datetime:
    reference = now or datetime.now(tz)
    if reference.tzinfo is None:
        reference = reference.replace(tzinfo=tz)
    return reference.astimezone(tz).replace(second=0, microsecond=0)


def _parse_clock(text: str) -> tuple[int, int] | None:
    """Extract an explicit clock time (``9``, ``9:30``, ``9 pm``, ``21:00``)."""
    # 12-hour form with an explicit am/pm (optionally "at"/"for" prefix).
    match = re.search(
        r"\b(?:at|for|by|around|@)?\s*(\d{1,2})(?::(\d{2}))?\s*(am|pm|a\.m\.|p\.m\.)\b",
        text,
        re.IGNORECASE,
    )
    if match:
        hour = int(match.group(1))
        minute = int(match.group(2) or 0)
        if not 1 <= hour <= 12 or minute > 59:
            return None
        meridiem = match.group(3).lower()[0]
        if meridiem == "p" and hour != 12:
            hour += 12
        if meridiem == "a" and hour == 12:
            hour = 0
        return hour, minute

    # 24-hour form "21:00" / "at 18:30".
    match = re.search(r"\b(?:at|for|by|around|@)?\s*(\d{1,2}):(\d{2})\b", text)
    if match:
        hour = int(match.group(1))
        minute = int(match.group(2))
        if 0 <= hour <= 23 and 0 <= minute <= 59:
            return hour, minute
        return None

    # Bare hour after a preposition ("at 9", "for 9").
    match = re.search(r"\b(?:at|for|by|around|@)\s+(\d{1,2})\b", text)
    if match:
        hour = int(match.group(1))
        if 0 <= hour <= 23:
            # 1..7 without meridiem is ambiguous; treat as the next sensible hour.
            return hour, 0
    return None


def _parse_relative(text: str, base: datetime) -> datetime | None:
    """Handle "in N minutes/hours/days/weeks" from the given base time."""
    word_numbers = {
        "one": 1,
        "two": 2,
        "three": 3,
        "four": 4,
        "five": 5,
        "six": 6,
        "seven": 7,
        "eight": 8,
        "nine": 9,
        "ten": 10,
        "eleven": 11,
        "twelve": 12,
    }
    match = re.search(
        r"\bin\s+(\d{1,3}|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)\s+"
        r"(minute|minutes|min|hour|hours|hr|hrs|day|days|week|weeks)\b",
        text,
        re.IGNORECASE,
    )
    if not match:
        return None
    raw = match.group(1).lower()
    amount = int(raw) if raw.isdigit() else word_numbers.get(raw, 0)
    unit = match.group(2).lower()
    if unit.startswith("min"):
        return base + timedelta(minutes=amount)
    if unit.startswith("h"):
        return base + timedelta(hours=amount)
    if unit.startswith("d"):
        return base + timedelta(days=amount)
    if unit.startswith("w"):
        return base + timedelta(weeks=amount)
    return None


def _resolve_target_date(text: str, base: datetime) -> tuple[datetime, bool]:
    """Resolve the calendar day referenced in ``text`` relative to ``base``."""
    if re.search(r"\bday after tomorrow\b", text):
        return base + timedelta(days=2), True
    if re.search(r"\btomorrow\b", text):
        return base + timedelta(days=1), True
    if re.search(r"\btoday\b", text) or re.search(r"\bthis\s+(?:morning|afternoon|evening|night)\b", text):
        return base, True
    weekday_match = re.search(
        r"\bnext\s+(monday|tuesday|wednesday|thursday|friday|saturday|sunday)\b", text
    )
    if weekday_match:
        wanted = _WEEKDAYS[weekday_match.group(1)]
        delta = (wanted - base.weekday()) % 7 or 7
        return base + timedelta(days=delta), True
    return base, False


def _day_bounds(day: datetime) -> tuple[str, str]:
    start = day.replace(hour=0, minute=0, second=0, microsecond=0)
    end = start.replace(hour=23, minute=59, second=59)
    return start.isoformat(), end.isoformat()


def parse_date_bounds(
    phrase: str, timezone_name: str | None = None, now: datetime | None = None
) -> tuple[str | None, str | None]:
    """Return the start/end of the day referenced in ``phrase`` (or ``(None, None)``).

    Used for "what tasks do I have tomorrow?" queries where no clock time is given.
    """
    text = (phrase or "").strip().lower()
    if not text:
        return None, None
    tz = resolve_timezone(timezone_name)
    base = _now(tz, now)
    relative = _parse_relative(text, base)
    if relative is not None:
        if re.search(r"\b(minute|minutes|min|hour|hours|hr|hrs)\b", text):
            return _day_bounds(base)
        return _day_bounds(relative)
    target, found = _resolve_target_date(text, base)
    if not found:
        return None, None
    return _day_bounds(target)


def parse_when(phrase: str, timezone_name: str | None = None, now: datetime | None = None) -> ParsedDateTime:
    """Parse the date/time portion of a transcript.

    Returns ``due_at`` (ISO string) when a full date *and* time are present, a
    ``clarification`` when only one half is present, or an empty result when the
    phrase contains no temporal information at all.
    """
    text = (phrase or "").strip().lower()
    if not text:
        return ParsedDateTime()

    tz = resolve_timezone(timezone_name)
    base = _now(tz, now)

    # Pure relative offset ("in two hours", "in 30 minutes").
    relative_dt = _parse_relative(text, base)
    if relative_dt is not None:
        return ParsedDateTime(due_at=relative_dt.replace(second=0, microsecond=0).isoformat(), matched=True)

    target_date, date_found = _resolve_target_date(text, base)

    clock = _parse_clock(text)
    part_match = re.search(r"\b(morning|afternoon|evening|night|noon|midnight)\b", text)
    if clock is None and part_match and part_match.group(1) in _PART_OF_DAY:
        clock = _PART_OF_DAY[part_match.group(1)]
        if not date_found:
            date_found = True
            target_date = base

    if not date_found and clock is None:
        return ParsedDateTime()

    if clock is None:
        return ParsedDateTime(clarification="What time should I use for that date?", matched=True)

    result = target_date.replace(hour=clock[0], minute=clock[1], second=0, microsecond=0)
    return ParsedDateTime(due_at=result.isoformat(), matched=True)


_SCHEDULE_PATTERNS = [
    r"\b(?:at|for|by|around|@)\s*\d{1,2}(?::\d{2})?\s*(?:am|pm|a\.m\.|p\.m\.)?\b",
    r"\b\d{1,2}(?::\d{2})?\s*(?:am|pm|a\.m\.|p\.m\.)\b",
    r"\b\d{1,2}:\d{2}\b",
    r"\bin\s+(?:\d{1,3}|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)\s+(?:minute|minutes|min|hour|hours|hr|hrs|day|days|week|weeks)\b",
    r"\b(?:today|tomorrow|tonight|day after tomorrow)\b",
    r"\bnext\s+(?:monday|tuesday|wednesday|thursday|friday|saturday|sunday)\b",
    r"\b(?:this\s+)?(?:morning|afternoon|evening|night|noon|midnight)\b",
    r"\b(?:monday|tuesday|wednesday|thursday|friday|saturday|sunday)\b",
]


def strip_schedule(text: str) -> str:
    """Remove recognised date/time phrases from a title, preserving the rest."""
    cleaned = text or ""
    for pattern in _SCHEDULE_PATTERNS:
        cleaned = re.sub(pattern, " ", cleaned, flags=re.IGNORECASE)
    # Remove dangling connectors left behind (e.g. trailing "for").
    cleaned = re.sub(r"\s+\b(?:at|for|by|on|around)\s*$", "", cleaned, flags=re.IGNORECASE)
    cleaned = re.sub(r"\s{2,}", " ", cleaned)
    return cleaned.strip(" ,.-")


def strip_command_words(text: str) -> str:
    """Remove leading polite/command filler words from a task title."""
    cleaned = re.sub(
        r"^(?:(?:please\s+)?(?:can you|could you|would you)\s+(?:please\s+)?|(?:please\s+)?(?:i want to|i need to)\s+|please\s+)",
        "",
        text.strip(),
        flags=re.IGNORECASE,
    )
    return cleaned.strip()
