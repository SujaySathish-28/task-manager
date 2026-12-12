"""Intent interpretation: AI provider first, deterministic rules as fallback."""

from __future__ import annotations

from ..config import settings
from .ai_intent import classify_with_ai
from .intent import IntentPlan, parse_transcript


async def interpret(transcript: str, timezone: str, language: str | None = None, context: list[dict[str, str]] | None = None) -> IntentPlan:
    """Interpret a transcript into an :class:`IntentPlan`.

    When an AI provider is configured it is tried first; any error or
    misconfiguration silently falls back to the offline multilingual rule parser
    so the assistant keeps working without external dependencies.
    """
    if settings.ai_configured:
        try:
            plan = await classify_with_ai(transcript, timezone, language, context)
        except Exception:  # noqa: BLE001 - never let provider failures break voice
            plan = None
        if plan is not None:
            return plan
    return parse_transcript(transcript, timezone, language)
