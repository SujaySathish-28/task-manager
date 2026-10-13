"""Rule-based intent parsing (pre-AI fallback).

This is a deterministic, allowlist-only parser that maps an English transcript to
a structured command.  It deliberately supports a finite command grammar; the AI
intent parser (larger language understanding, multilingual) is implemented in a
later phase on top of the same send-to-Express contract.
"""

from __future__ import annotations

import re
from datetime import datetime, timedelta
from zoneinfo import ZoneInfo

from ..schemas import VoiceCommandResult


def _date_time(text: str, timezone: str) -> tuple[str | None, str | None]:
    date_match = re.search(r"\b(today|tomorrow)\b", text, re.I)
    time_match = re.search(r"\bat\s+(\d{1,2})(?::(\d{2}))?\s*(am|pm)\b", text, re.I)
    if not date_match and not time_match:
        return None, None
    if not timezone:
        return None, "What timezone should I use for that date and time?"
    if not time_match:
        return None, "What time should I use for that date?"
    hour = int(time_match.group(1))
    minute = int(time_match.group(2) or 0)
    if hour < 1 or hour > 12 or minute > 59:
        return None, "What valid time should I use?"
    if time_match.group(3).lower() == "pm" and hour != 12:
        hour += 12
    if time_match.group(3).lower() == "am" and hour == 12:
        hour = 0
    now = datetime.now(ZoneInfo(timezone)).replace(second=0, microsecond=0)
    if date_match and date_match.group(1).lower() == "tomorrow":
        now += timedelta(days=1)
    return now.replace(hour=hour, minute=minute).isoformat(), None


def parse_transcript(transcript: str, timezone: str = "UTC") -> VoiceCommandResult:
    text = transcript.strip().rstrip(".!?")
    match = re.match(r"(?:create|add) (?:a )?task(?: named| called| titled)? (.+)", text, re.I)
    if match:
        raw_title = match.group(1).strip()
        due_at, clarification = _date_time(raw_title, timezone)
        title = re.sub(r"\b(?:today|tomorrow)\b|\bat\s+\d{1,2}(?::\d{2})?\s*(?:am|pm)\b", "", raw_title, flags=re.I)
        title = re.sub(r"\s+", " ", title).strip()
        return VoiceCommandResult(success=True, transcript=transcript, intent="create_task", parameters={"title": title, "dueAt": due_at, "priority": "High" if "high priority" in text.lower() else "Medium"}, clarificationQuestion=clarification, requiresConfirmation=not bool(clarification))
    match = re.match(r"(?:show|list) (?:my )?(pending|in progress|completed)? ?tasks", text, re.I)
    if match:
        return VoiceCommandResult(success=True, transcript=transcript, intent="list_tasks", parameters={"status": match.group(1)}, requiresConfirmation=False)
    return VoiceCommandResult(success=True, transcript=transcript, clarificationQuestion="I could not identify a supported command. Try: Create a task named Study.", requiresConfirmation=False)