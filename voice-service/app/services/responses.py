"""Multilingual response generation.

Turns the verified result of an Express task operation into a sentence in the
language the user spoke.  English, Hindi, Kannada and Telugu are covered with
templates; any other language falls back to English rather than pretending to
support a language we cannot render.
"""

from __future__ import annotations

from datetime import datetime

from .datetime_utils import resolve_timezone
from .intent import IntentPlan

_SUPPORTED = ("en", "hi", "kn", "te")

_TEMPLATES: dict[str, dict[str, str]] = {
    "create_task": {
        "en": "Your {title} task has been created{when}.",
        "hi": "आपका {title} कार्य{when} बन गया है।",
        "kn": "ನಿಮ್ಮ {title} ಕೆಲಸ{when} ರಚಿಸಲಾಗಿದೆ.",
        "te": "మీ {title} పని{when} సృష్టించబడింది.",
    },
    "update_task": {
        "en": "Your {title} task has been updated{when}.",
        "hi": "आपका {title} कार्य{when} अपडेट कर दिया गया है।",
        "kn": "ನಿಮ್ಮ {title} ಕೆಲಸ{when} ನವೀಕರಿಸಲಾಗಿದೆ.",
        "te": "మీ {title} పని{when} నవీకరించబడింది.",
    },
    "complete_task": {
        "en": "Your {title} task has been marked as completed.",
        "hi": "आपका {title} कार्य पूरा हो गया है।",
        "kn": "ನಿಮ್ಮ {title} ಕೆಲಸ ಪೂರ್ಣಗೊಂಡಿದೆ.",
        "te": "మీ {title} పని పూర్తయింది.",
    },
    "delete_task": {
        "en": "Your {title} task has been deleted.",
        "hi": "आपका {title} कार्य हटा दिया गया है।",
        "kn": "ನಿಮ್ಮ {title} ಕೆಲಸ ಅಳಿಸಲಾಗಿದೆ.",
        "te": "మీ {title} పని తొలగించబడింది.",
    },
    "list_tasks": {
        "en": "You have {count} task{s}.",
        "hi": "आपके पास {count} कार्य हैं।",
        "kn": "ನಿಮ್ಮ ಬಳಿ {count} ಕೆಲಸಗಳಿವೆ.",
        "te": "మీకు {count} పనులు ఉన్నాయి.",
    },
    "get_task_done": {
        "en": "Yes, you have completed your {title} task.",
        "hi": "हाँ, आपने अपना {title} कार्य पूरा कर लिया है।",
        "kn": "ಹೌದು, ನೀವು ನಿಮ್ಮ {title} ಕೆಲಸವನ್ನು ಪೂರ್ಣಗೊಳಿಸಿದ್ದೀರಿ.",
        "te": "అవును, మీరు మీ {title} పనిని పూర్తి చేశారు.",
    },
    "get_task_pending": {
        "en": "No, you have not completed your {title} task yet.",
        "hi": "नहीं, आपने अभी तक अपना {title} कार्य पूरा नहीं किया है।",
        "kn": "ಇಲ್ಲ, ನೀವು ಇನ್ನೂ ನಿಮ್ಮ {title} ಕೆಲಸವನ್ನು ಪೂರ್ಣಗೊಳಿಸಿಲ್ಲ.",
        "te": "లేదు, మీరు ఇంకా మీ {title} పనిని పూర్తి చేయలేదు.",
    },
    "delete_confirm": {
        "en": "This will permanently delete {title}. Please confirm to proceed.",
        "hi": "इससे {title} हमेशा के लिए हट जाएगा। जारी रखने के लिए पुष्टि करें।",
        "kn": "ಇದು {title} ಅನ್ನು ಶಾಶ್ವತವಾಗಿ ಅಳಿಸುತ್ತದೆ. ಮುಂದುವರಿಯಲು ದೃಢೀಕರಿಸಿ.",
        "te": "ఇది {title}ను శాశ్వతంగా తొలగిస్తుంది. కొనసాగించడానికి నిర్ధారించండి.",
    },
    "not_found": {
        "en": "I couldn't find a task named {title}.",
        "hi": "{title} नाम का कोई कार्य नहीं मिला।",
        "kn": "{title} ಎಂಬ ಕೆಲಸ ಸಿಗಲಿಲ್ಲ.",
        "te": "{title} అనే పని కనుగొనబడలేదు.",
    },
    "ambiguous": {
        "en": "I found multiple tasks named {title}. Please be more specific.",
        "hi": "{title} नाम के कई कार्य मिले। कृपया और स्पष्ट करें।",
        "kn": "{title} ಎಂಬ ಹಲವು ಕೆಲಸಗಳು ಸಿಕ್ಕಿವೆ. ದಯವಿಟ್ಟು ಸ್ಪಷ್ಟಪಡಿಸಿ.",
        "te": "{title} అనే పలు పనులు కనుగొనబడ్డాయి. దయచేసి స్పష్టం చేయండి.",
    },
    "backend_error": {
        "en": "I couldn't complete that because the task service is unavailable. Please try again.",
        "hi": "कार्य सेवा उपलब्ध न होने के कारण मैं वह पूरा नहीं कर सका। कृपया पुनः प्रयास करें।",
        "kn": "ಕೆಲಸ ಸೇವೆ ಲಭ್ಯವಿಲ್ಲದ ಕಾರಣ ನಾನು ಅದನ್ನು ಪೂರ್ಣಗೊಳಿಸಲಿಲ್ಲ. ದಯವಿಟ್ಟು ಮತ್ತೆ ಪ್ರಯತ್ನಿಸಿ.",
        "te": "పని సేవ అందుబాటులో లేనందున నేను దానిని పూర్తి చేయలేకపోయాను. దయచేసి మళ్లీ ప్రయత్నించండి.",
    },
}

_WHEN_CONNECTOR = {"en": " for {value}", "hi": " — {value}", "kn": " — {value}", "te": " — {value}"}


def _lang(language: str | None) -> str:
    normalized = (language or "en")[:2].lower()
    return normalized if normalized in _SUPPORTED else "en"


def _text(key: str, language: str | None, **kwargs) -> str:
    template = _TEMPLATES[key][_lang(language)]
    return template.format(**kwargs).strip()


def _format_when(iso: str | None, timezone: str, language: str | None) -> str:
    if not iso:
        return ""
    try:
        moment = datetime.fromisoformat(iso.replace("Z", "+00:00")).astimezone(resolve_timezone(timezone))
    except ValueError:
        return ""
    if _lang(language) == "en":
        rendered = moment.strftime("%I:%M %p").lstrip("0") + moment.strftime(" on %d %b")
    else:
        rendered = moment.strftime("%d %b, %H:%M")
    return _WHEN_CONNECTOR[_lang(language)].format(value=rendered)


def _title(plan: IntentPlan, task: dict | None) -> str:
    if isinstance(task, dict):
        name = task.get("title") or task.get("name")
        if name:
            return str(name)
    value = (plan.parameters or {}).get("title")
    return str(value) if value else "task"


def build_message(plan: IntentPlan, express_response: dict, timezone: str, language: str | None) -> str | None:
    """Return a spoken-ready sentence derived from the verified Express result."""
    language = language or plan.language
    data = express_response.get("data") if isinstance(express_response, dict) else None
    if not isinstance(data, dict):
        return express_response.get("message") if isinstance(express_response, dict) else None

    command = data.get("command") or {}
    title = command.get("title") or (plan.parameters or {}).get("title")

    # Destructive confirmation prompt.
    if data.get("requiresConfirmation"):
        return _text("delete_confirm", language, title=title or "that task")

    # Ambiguous match returned by Express.
    clarification = data.get("clarification")
    if isinstance(clarification, dict) and clarification.get("question"):
        return _text("ambiguous", language, title=title or "that task")

    result = data.get("result")
    if not isinstance(result, dict):
        return data.get("message") or express_response.get("message")

    payload = result.get("data") or {}
    status = command.get("status")

    if plan.action == "create_task":
        return _text("create_task", language, title=_title(plan, result.get("data", {}).get("task")), when=_format_when((plan.parameters or {}).get("dueAt"), timezone, language))
    if plan.action == "update_task":
        task = result.get("data", {}).get("task")
        when = _format_when((task or {}).get("dueDateTime") if isinstance(task, dict) else None, timezone, language)
        return _text("update_task", language, title=_title(plan, task), when=when)
    if plan.action == "complete_task":
        task = result.get("data", {}).get("task")
        return _text("complete_task", language, title=_title(plan, task))
    if plan.action == "delete_task":
        return _text("delete_task", language, title=title or "that")
    if plan.action == "get_task":
        task = result.get("data", {}).get("task") or {}
        done = str(task.get("status", "")).lower() == "completed"
        key = "get_task_done" if done else "get_task_pending"
        return _text(key, language, title=_title(plan, task))
    if plan.action == "list_tasks":
        tasks = (result.get("data") or {}).get("tasks") or []
        count = len(tasks)
        plural = "" if count == 1 else "s"
        return _text("list_tasks", language, count=count, s=plural)
    # To-Do operations and anything else: keep the server message.
    return result.get("message") or data.get("message") or "Done."


def error_message(language: str | None, status: int | None = None, fallback: str | None = None) -> str:
    """A safe sentence for a failed operation (never claims success)."""
    if status in {502, 503, 504} or fallback is None:
        return _text("backend_error", language)
    return fallback
