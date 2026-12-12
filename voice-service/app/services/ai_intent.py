"""Optional AI intent provider (OpenAI-compatible Chat Completions).

When ``LLM_PROVIDER``/``LLM_MODEL``/``LLM_API_KEY``/``LLM_API_URL`` are all set,
transcripts are sent to the configured model with a strict JSON contract and the
reply is validated with Pydantic (:class:`app.schemas.AIIntent`) before it is
turned into an :class:`~app.services.intent.IntentPlan`.

Security boundaries enforced here:
* the model never returns code, URLs, user IDs or task IDs that we trust blindly;
* only the allowlisted action/target vocabulary survives validation;
* dates are re-validated (and re-parsed from the raw transcript when the model's
  timestamp is unusable), so a hallucinated timestamp can't reach the database;
* provider failures fall back to the deterministic rule parser.
"""

from __future__ import annotations

import asyncio
import json
import logging
import time
from datetime import datetime

import httpx

from ..config import settings
from ..schemas import ACTION_TARGETS, AIIntent
from .datetime_utils import parse_when, resolve_timezone
from .intent import IntentPlan

logger = logging.getLogger(__name__)

_SYSTEM_PROMPT = """You are a conversational assistant for a personal task manager. Interpret
the latest user turn in natural English, including paraphrases and polite requests.
Use recent conversation context when the user answers a clarification question.
You handle scheduled tasks and independent To-Do lists only.
Respond with ONLY a JSON object (no markdown) using this schema:
{{
    "action": one of {actions} or "respond",
    "assistant_response": string|null, // conversational reply; no task/list operation
  "title": string|null,             // task/item title, in the user's own words
  "description": string|null,
  "due_datetime": string|null,      // ISO 8601 with timezone offset, or null
  "priority": "Low"|"Medium"|"High"|null,
  "status": "Pending"|"In Progress"|"Completed"|null,
  "list_name": string|null,
  "date_from": string|null,         // ISO 8601; for "tasks tomorrow" style listing
  "date_to": string|null,
  "needs_clarification": boolean,
  "clarification_question": string|null
}}
Rules:
- Current time is {now} in timezone {timezone}. Resolve "today", "tomorrow",
  "next Monday", "in two hours", "this evening" relative to that.
- Use action "get_task" for questions like "have I completed X?".
- Use action "list_tasks" with "status" or date range for listings.
- Never invent a task title that is not implied by the user. If unsure, set
  needs_clarification true and ask a short question.
- Use only an allowlisted action. This service plans actions; it never claims
    an operation happened. The authenticated Express API performs the operation.
- If the request is unrelated to task or To-Do management, ask a clarification.
- For greetings, general questions, or conversational turns that need no data
    operation, use action "respond" and provide a concise assistant_response.
- Keep assistant_response short enough to speak aloud: normally one or two
    sentences and under 240 characters.
- Never say a task/list was changed or retrieved unless an allowlisted action
    is selected and the Express API later returns a verified result.
- Do not output URLs, code, or identifiers.
"""


def _build_messages(transcript: str, timezone: str, context: list[dict[str, str]] | None = None) -> list[dict[str, str]]:
    now = datetime.now(resolve_timezone(timezone)).replace(second=0, microsecond=0).isoformat()
    system = _SYSTEM_PROMPT.format(
        actions=sorted(ACTION_TARGETS.keys()),
        now=now,
        timezone=timezone,
    )
    messages = [{"role": "system", "content": system}]
    for turn in (context or [])[-10:]:
        role = turn.get("role")
        content = turn.get("content", "").strip()
        if role in {"user", "assistant"} and content:
            messages.append({"role": role, "content": content[:1000]})
    messages.append({"role": "user", "content": transcript})
    return messages


def _coerce_datetime(value: str | None, transcript: str, timezone: str) -> str | None:
    """Trust an ISO timestamp only if it is parseable; otherwise re-derive it."""
    if value:
        try:
            return datetime.fromisoformat(value.replace("Z", "+00:00")).isoformat()
        except ValueError:
            logger.warning("AI returned an unparseable due_datetime; re-parsing transcript")
    parsed = parse_when(transcript, timezone)
    return parsed.due_at


def _to_plan(ai: AIIntent, transcript: str, timezone: str, language: str | None) -> IntentPlan:
    from .intent import detect_language_from_text

    action = ai.action
    if action == "respond":
        return IntentPlan(
            assistant_response=(ai.assistant_response or "I’m here to help with your tasks and To-Do lists."),
            language=language or detect_language_from_text(transcript),
            unsupported=False,
            raw=transcript,
        )
    target = ACTION_TARGETS[action][0]
    parameters: dict = {}
    if action == "create_task":
        parameters["title"] = (ai.title or "").strip() or None
        parameters["dueAt"] = _coerce_datetime(ai.due_datetime, transcript, timezone)
        parameters["priority"] = ai.priority or "Medium"
    elif action == "update_task":
        parameters = {
            "title": (ai.title or "").strip() or None,
            "dueAt": _coerce_datetime(ai.due_datetime, transcript, timezone),
            "status": ai.status,
            "priority": ai.priority,
        }
    elif action in {"get_task", "complete_task", "delete_task"}:
        parameters = {"title": (ai.title or "").strip() or None, "targetItemId": ai.target_item_id}
    elif action == "list_tasks":
        parameters = {"status": ai.status}
        if ai.date_from or ai.date_to:
            parameters["dateFrom"] = ai.date_from
            parameters["dateTo"] = ai.date_to
    elif action in {"create_todo_list", "rename_todo_list", "delete_todo_list", "list_todo_items"}:
        parameters = {"listName": (ai.list_name or "").strip() or None, "title": (ai.title or "").strip() or None}
    else:
        parameters = {
            "title": (ai.title or "").strip() or None,
            "listName": (ai.list_name or "").strip() or None,
            "targetItemId": ai.target_item_id,
        }
    return IntentPlan(
        action=action,
        target=target,
        parameters=parameters,
        clarification=ai.clarification_question if ai.needs_clarification else None,
        language=language or detect_language_from_text(transcript),
        requires_confirmation=action.startswith("delete_"),
        unsupported=False,
        raw=transcript,
    )


async def classify_with_ai(transcript: str, timezone: str, language: str | None = None, context: list[dict[str, str]] | None = None) -> IntentPlan | None:
    """Return a validated plan from the AI provider, or ``None`` if unavailable."""
    if not settings.ai_configured:
        return None

    headers = {
        "Authorization": f"Bearer {settings.llm_api_key}",
        "Content-Type": "application/json",
    }
    body = {
        "model": settings.llm_model,
        "temperature": 0,
        "response_format": {"type": "json_object"},
        "messages": _build_messages(transcript, timezone, context),
    }
    if settings.llm_provider.strip().lower() == "groq":
        body["reasoning_effort"] = settings.llm_reasoning_effort
        body["max_completion_tokens"] = settings.llm_max_completion_tokens

    started = time.perf_counter()
    last_error: Exception | None = None
    for attempt in range(settings.ai_max_retries + 1):
        try:
            async with httpx.AsyncClient(timeout=settings.ai_timeout_seconds) as client:
                response = await client.post(settings.llm_endpoint, json=body, headers=headers)
            if response.status_code in {429, 500, 502, 503, 504} and attempt < settings.ai_max_retries:
                await asyncio.sleep(0.4 * (attempt + 1))
                continue
            response.raise_for_status()
            payload = response.json()
            content = payload.get("choices", [{}])[0].get("message", {}).get("content")
            if not content:
                raise ValueError("provider returned no content")
            data = json.loads(content)
            ai = AIIntent.model_validate(data)
            logger.info("AI intent completed in %.0f ms", (time.perf_counter() - started) * 1000)
            return _to_plan(ai, transcript, timezone, language)
        except (httpx.TimeoutException, httpx.HTTPError, ValueError, json.JSONDecodeError) as exc:
            last_error = exc
            if attempt >= settings.ai_max_retries:
                break

    logger.warning("AI intent provider unavailable, using rule parser: %s", type(last_error).__name__ if last_error else "unknown")
    return None
