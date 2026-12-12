"""Multilingual intent parsing for voice commands.

The parser turns a raw transcript into a validated plan that uses the same
action/target vocabulary the Express API already understands.  It is a
deterministic, allowlist-only parser: it recognises a finite but practical set of
command phrasings in English, Hindi, Kannada and Telugu, extracts the task title,
and resolves natural-language dates/times in the caller's timezone.

The optional AI provider (:mod:`app.services.ai_intent`) sits in front of this
parser when configured; this module is always the offline fallback and the
validator for AI output.
"""

from __future__ import annotations

import re
from dataclasses import dataclass, field

from .datetime_utils import DEFAULT_TIMEZONE, parse_when, strip_command_words, strip_schedule

# ---------------------------------------------------------------------------
# Keyword sets (lower-cased).  Non-Latin scripts are matched with plain
# substring checks because ``\b`` is unreliable for Indic scripts.
# ---------------------------------------------------------------------------

_LIST_VERBS = (
    "show", "list", "see", "view", "display",
    "what are", "what's", "whats", "what tasks", "which tasks", "tasks do i",
    "tasks for", "how many tasks",
    "दिखाओ", "दिखा", "बताओ", "सूची", "देखो", "कौन", "कौन से", "कौनसे",
    "कितने",
    "ತೋರಿಸು", "ತೋರಿಸಿ", "ಪಟ್ಟಿ", "ಎಷ್ಟು", "ಯಾವ",
    "చూపించు", "చూపించి", "జాబితా", "ఏమి", "ఏమున్నాయి", "ఎన్ని", "ఏవి",
)
_PENDING_WORDS = (
    "pending", "not done", "incomplete", "unfinished", "open", "todo", "to-do",
    "बाकी", "पेंडिंग", "अपूर्ण", "शेष",
    "ಬಾಕಿ", "ಪೆಂಡಿಂಗ್", "ಅಪೂರ್ಣ", "ಬಾಕಿಯಿರುವ",
    "పెండింగ్", "పూర్తికాని", "మిగిలిన",
)
_COMPLETED_WORDS = (
    "completed", "complete", "done", "finished", "closed",
    "पूरा", "पूर्ण", "समाप्त", "हो गया", "हो चुका",
    "ಪೂರ್ಣ", "ಮುಗಿದ", "ಪೂರ್ಣಗೊಂಡ", "ಆಗಿದೆ",
    "పూర్తి", "పూర్తయిన", "పూర్తయింది",
)
_CREATE_VERBS = (
    "create", "add", "make", "new task", "set up", "schedule a task",
    "बनाओ", "बनाएं", "बना", "जोड़ो", "जोड़", "जोड़ें", "नया कार्य",
    "ರಚಿಸು", "ರಚಿಸಿ", "ಸೇರಿಸು", "ಹೊಸ ಕೆಲಸ",
    "సృష్టించు", "జోడించు", "జోడించి", "కొత్త",
)
_COMPLETE_VERBS = (
    "mark", "complete", "finish", "completed",
    "पूरा करो", "पूरा कर", "पूर्ण करो", "पूर्ण कर", "समाप्त करो", "कर दो",
    "ಪೂರ್ಣಗೊಳಿಸು", "ಮುಗಿಸು", "ಪೂರ್ಣ ಮಾಡು",
    "పూర్తి చేయి", "పూర్తిచేయి", "పూర్తి చేయండి",
)
_DELETE_VERBS = (
    "delete", "remove", "erase", "get rid of", "drop",
    "हटाओ", "हटा", "मिटाओ", "मिटा", "डिलीट", "निकालो",
    "ಅಳಿಸು", "ಅಳಿಸಿ", "ತೆಗೆದುಹಾಕು", "ಡಿಲೀಟ್",
    "తొలగించు", "తొలగించి", "డిలీట్", "తీసివేయి",
)
_UPDATE_VERBS = (
    "change", "reschedule", "update", "move", "postpone", "shift",
    "बदलो", "बदल", "बदलें", "स्थानांतरित",
    "ಬದಲಾಯಿಸು", "ಬದಲಾಯಿಸಿ", "ಮರುನಿಗದಿ",
    "మార్చు", "మార్చి", "మార్చండి",
)
_STATUS_VERBS = (
    "have i completed", "did i complete", "did i finish", "have i finished",
    "is it completed", "is it done", "status of", "status for", "check status",
    "did i do", "have i done",
    "क्या मैंने", "स्थिति", "हो गया क्या", "पूरा किया",
    "ಸ್ಥಿತಿ", "ಪೂರ್ಣವಾಗಿದೆಯೇ", "ಮುಗಿದಿದೆಯೇ",
    "స్థితి", "పూర్తయిందా", "పూర్తయ్యిందా",
)

_PRIORITY_HIGH = ("high priority", "urgent", "important", "asap", "urgent priority")
_PRIORITY_LOW = ("low priority", "not urgent", "whenever")

_TASK_WORDS = (
    "task", "tasks", "to-do", "todo", "टास्क", "कार्य", "काम",
    "ಟಾಸ್ಕ್", "ಕೆಲಸ", "ಟాస్క్", "పని",
)

# Filler words removed when extracting a title from a code-switched command.
_MIXED_STOPWORDS = (
    "please", "task", "tasks", "to-do", "todo", "create", "add", "make", "new",
    "टास्क", "कार्य", "काम", "बनाओ", "बनाएं", "बना", "जोड़ो", "जोड़", "करो", "का", "की", "को", "के", "में",
    "आज", "कल", "शाम", "सुबह", "दोपहर", "रात", "बजे",
    "ಟಾಸ್ಕ್", "ಕೆಲಸ", "ರಚಿಸು", "ಸೇರಿಸು", "ಮಾಡು", "ನಾಳೆ", "ಇಂದು", "ಬೆಳಗ್ಗೆ", "ಸಂಜೆ", "ರಾತ್ರಿ", "ಗಂಟೆಗೆ", "ಗಂಟೆ",
    "టాస్క్", "పని", "సృష్టించు", "జోడించు", "చేయి", "చేయండి", "రేపు", "ఈరోజు", "ఉదయం", "సాయంత్రం", "రాత్రి", "గంటలకు", "గంట",
)

_LANGUAGE_SCRIPTS = [
    ("hi", re.compile(r"[\u0900-\u097F]")),
    ("kn", re.compile(r"[\u0C80-\u0CFF]")),
    ("te", re.compile(r"[\u0C00-\u0C7F]")),
]


@dataclass(slots=True)
class IntentPlan:
    """A validated plan for a single voice command."""

    action: str | None = None
    target: str | None = None
    parameters: dict = field(default_factory=dict)
    clarification: str | None = None
    assistant_response: str | None = None
    language: str | None = None
    requires_confirmation: bool = False
    unsupported: bool = False
    raw: str | None = None

    @property
    def needs_clarification(self) -> bool:
        return bool(self.clarification)


def detect_language_from_text(text: str) -> str | None:
    """Best-effort language guess from the transcript's writing system."""
    for code, pattern in _LANGUAGE_SCRIPTS:
        if pattern.search(text or ""):
            return code
    return None


def _contains(text: str, keywords: tuple[str, ...]) -> bool:
    return any(keyword in text for keyword in keywords)


def _first_match(text: str, patterns: list[str]) -> re.Match[str] | None:
    for pattern in patterns:
        match = re.search(pattern, text, re.IGNORECASE)
        if match:
            return match
    return None


def _clean_title(value: str | None) -> str:
    if not value:
        return ""
    cleaned = strip_command_words(strip_schedule(value))
    cleaned = re.sub(r"\s+(?:with\s+)?(?:low|medium|high)\s+priority\s*$", "", cleaned, flags=re.IGNORECASE)
    cleaned = re.sub(r"\s+(?:with\s+)?(?:urgent|important)\s*$", "", cleaned, flags=re.IGNORECASE)
    cleaned = re.sub(r"^(?:for|about)\s+", "", cleaned, flags=re.IGNORECASE)
    cleaned = re.sub(r"^(?:the|my|a|an)\s+", "", cleaned, flags=re.IGNORECASE)
    cleaned = re.sub(r"\b(?:task|tasks|to-?do list|list)\b", " ", cleaned, flags=re.IGNORECASE)
    cleaned = re.sub(r"\s{2,}", " ", cleaned)
    return cleaned.strip(" ,.-'\"")


def _generic_title(text: str) -> str:
    """Best-effort title extraction for code-switched / non-English commands."""
    cleaned = strip_schedule(text)
    for word in _MIXED_STOPWORDS:
        if re.fullmatch(r"[a-z\-]+", word):
            cleaned = re.sub(rf"\b{re.escape(word)}\b", " ", cleaned, flags=re.IGNORECASE)
        else:
            cleaned = cleaned.replace(word, " ")
    cleaned = re.sub(r"\d+", " ", cleaned)
    cleaned = re.sub(r"\s{2,}", " ", cleaned)
    return cleaned.strip(" ,.-'\"")


def _priority(text: str) -> str:
    lowered = text.lower()
    if any(word in lowered for word in _PRIORITY_LOW):
        return "Low"
    if any(word in lowered for word in _PRIORITY_HIGH) or "high" in lowered and "priority" in lowered:
        return "High"
    return "Medium"


def _date_range(transcript: str, timezone: str) -> tuple[str | None, str | None, str | None]:
    """Resolve a single-day range for "what tasks do I have tomorrow"."""
    from .datetime_utils import parse_date_bounds

    start, end = parse_date_bounds(transcript, timezone)
    if start is None:
        return None, None, None
    return start, end, None


def parse_transcript(transcript: str, timezone: str = DEFAULT_TIMEZONE, language: str | None = None) -> IntentPlan:
    """Parse a transcript into an :class:`IntentPlan` (rule-based fallback)."""
    raw = (transcript or "").strip()
    text = strip_command_words(raw.rstrip(" .!?।"))
    low = text.lower()
    detected = language or detect_language_from_text(text)
    base = {"language": detected, "raw": raw}

    unsupported = IntentPlan(
        unsupported=True,
        clarification="I could not identify a supported command. Try: \u201cCreate a task named Study for 9 PM today.\u201d",
        **base,
    )

    if not text:
        return unsupported

    if re.search(r"\b(?:show|list|display|view)\b.*\b(?:my\s+)?(?:to[ -]?do\s+)?lists\b", low):
        return IntentPlan(action="list_todo_lists", target="todo_lists", parameters={}, **base)

    # --- Status check: "Have I completed Study?", "क्या मैंने Study पूरा किया?" ---
    status_patterns = [
        r"^(?:have|did)\s+i\s+(?:already\s+)?(?:completed|complete|finished|finish|done)\s+(.+)$",
        r"^is\s+(.+?)\s+(?:already\s+)?(?:completed|complete|done|finished)$",
        r"^status\s+(?:of|for)\s+(.+)$",
        r"^check\s+(?:the\s+)?status\s+(?:of|for)\s+(.+)$",
        r"^(?:क्या\s+मैंने|मैंने)\s+(.+?)\s+(?:पूरा|पूर्ण|समाप्त)\s+किया",
        r"^(.+?)\s+(?:पूरा|पूर्ण)\s+(?:हुआ|हुई)?\s*(?:क्या|क्या\?)?$",
        r"^(.+?)\s+ಪೂರ್ಣವಾಗಿದೆಯೇ$",
        r"^(.+?)\s+పూర్తయిందా$",
    ]
    match = _first_match(text, status_patterns)
    if match:
        title = _clean_title(match.group(1))
        return IntentPlan(action="get_task", target="task", parameters={"title": title}, **base)

    # --- Delete ---
    delete_patterns = [
        r"^(?:delete|remove|erase|drop|get\s+rid\s+of)\s+(?:the\s+)?(?:task\s+)?(?:named|called|titled)?\s*(.+)$",
        r"^(.+?)\s+(?:को\s+)?(?:हटाओ|हटा\s+दो|मिटाओ|डिलीट\s+करो|निकालो)$",
        r"^(.+?)\s+(?:ಅಳಿಸು|ಅಳಿಸಿ|ತೆಗೆದುಹಾಕು|ಡಿಲೀಟ್)$",
        r"^(.+?)\s+(?:తొలగించు|తొలగించి|డిలీట్|తీసివేయి)$",
    ]
    match = _first_match(text, delete_patterns)
    if match:
        title = _clean_title(match.group(1))
        if not title:
            return IntentPlan(clarification="Which task should I delete?", **base)
        return IntentPlan(action="delete_task", target="task", parameters={"title": title}, requires_confirmation=True, **base)

    # --- Complete ---
    complete_patterns = [
        r"^mark\s+(.+?)\s+as\s+(?:completed|complete|done|finished)$",
        r"^(?:complete|finish)\s+(?:the\s+)?(?:task\s+)?(?:named|called|titled)?\s*(.+?)(?:\s+task)?$",
        r"^(.+?)\s+(?:पूरा|पूर्ण|समाप्त)\s+(?:करो|कर\s+दो|कर)$",
        r"^(.+?)\s+(?:ಪೂರ್ಣಗೊಳಿಸು|ಮುಗಿಸು|ಪೂರ್ಣ\s+ಮಾಡು)$",
        r"^(.+?)\s+(?:పూర్తి\s+చేయి|పూర్తిచేయి|పూర్తి\s+చేయండి)$",
    ]
    match = _first_match(text, complete_patterns)
    if match and _contains(low, _COMPLETE_VERBS):
        title = _clean_title(match.group(1))
        if not title:
            return IntentPlan(clarification="Which task should I mark as completed?", **base)
        return IntentPlan(action="complete_task", target="task", parameters={"title": title}, **base)

    # --- Update / reschedule ---
    update_patterns = [
        r"^(?:change|reschedule|update|move|postpone)\s+(?:my\s+)?(.+?)\s+(?:task\s+)?to\s+(.+)$",
        r"^(.+?)\s+को\s+(.+?)\s+(?:में\s+)?(?:बदलो|बदल|बदल\s+दो)$",
        r"^(.+?)\s+(.+?)\s+(?:ಗೆ|ಗೆ\s+)?(?:ಬದಲಾಯಿಸು|ಬದಲಾಯಿಸಿ)$",
        r"^(.+?)\s+(.+?)\s+(?:కి|కు)?\s*(?:మార్చు|మార్చి)$",
    ]
    match = _first_match(text, update_patterns)
    if match:
        title = _clean_title(match.group(1))
        schedule_phrase = match.group(2)
        when = parse_when(f"today at {schedule_phrase}" if not re.search(r"\d", schedule_phrase) else schedule_phrase, timezone)
        if not when.matched:
            when = parse_when(text, timezone)
        if when.clarification:
            return IntentPlan(action="update_task", target="task", parameters={"title": title}, clarification=when.clarification, **base)
        if not title:
            return IntentPlan(clarification="Which task should I reschedule?", **base)
        status = None
        if "completed" in low:
            status = "Completed"
        elif "pending" in low:
            status = "Pending"
        return IntentPlan(action="update_task", target="task", parameters={"title": title, "dueAt": when.due_at, "status": status, "priority": _priority(text)}, **base)

    # --- List ---
    if _contains(low, _LIST_VERBS) or low.startswith(("show", "list")):
        if _contains(low, _COMPLETED_WORDS) and "not completed" not in low:
            return IntentPlan(action="list_tasks", target="tasks", parameters={"status": "Completed"}, **base)
        if _contains(low, _PENDING_WORDS):
            return IntentPlan(action="list_tasks", target="tasks", parameters={"status": "Pending"}, **base)
        date_from, date_to, _ = _date_range(text, timezone)
        if date_from:
            return IntentPlan(action="list_tasks", target="tasks", parameters={"dateFrom": date_from, "dateTo": date_to}, **base)
        return IntentPlan(action="list_tasks", target="tasks", parameters={}, **base)

    # --- Create ---
    create_patterns = [
        r"^(?:create|add|make)\s+(?:a\s+)?(?:new\s+)?(?:task|reminder|to-?do|item)\s*(?:named|called|titled|for|about)?\s*[:,-]?\s*(.+)$",
        r"^(?:create|add|make)\s+(?:a\s+)?(.+?)(?:\s+task)?$",
        r"^(?:बनाओ|बनाएं|जोड़ो|जोड़|नया\s+कार्य)\s+(.+?)(?:\s+टास्क)?$",
        r"^(.+?)\s+(?:टास्क|कार्य)\s+(?:बनाओ|बनाएं|जोड़ो)$",
        r"^(?:ರಚಿಸು|ಸೇರಿಸು|ಹೊಸ\s+ಕೆಲಸ)\s+(.+)$",
        r"^(.+?)\s+(?:ಕೆಲಸ|ಟಾಸ್ಕ್)\s+(?:ರಚಿಸು|ಸೇರಿಸು)$",
        r"^(?:సృష్టించు|జోడించు|కొత్త\s+టాస్క్)\s+(.+)$",
        r"^(.+?)\s+(?:టాస్క్|పని)\s+(?:సృష్టించు|జోడించు)$",
    ]
    match = _first_match(text, create_patterns)
    if match:
        when = parse_when(text, timezone)
        title = _clean_title(match.group(1))
        # If the captured title still carries the schedule, strip it again.
        if not title and when.due_at:
            title = _clean_title(re.sub(r"\b(?:task|reminder)\b", "", text, flags=re.IGNORECASE))
        if when.clarification:
            return IntentPlan(action="create_task", target="task", parameters={"title": title}, clarification=when.clarification, **base)
        if not title:
            return IntentPlan(clarification="What should I name the task?", **base)
        return IntentPlan(
            action="create_task",
            target="task",
            parameters={"title": title, "dueAt": when.due_at, "priority": _priority(text)},
            **base,
        )

    # Mixed-script / code-switched create, e.g. "नाळे ... Study task create माडु".
    if _contains(low, _CREATE_VERBS) or _contains(low, _TASK_WORDS):
        when = parse_when(text, timezone)
        title = _generic_title(text)
        if when.clarification:
            return IntentPlan(action="create_task", target="task", parameters={"title": title}, clarification=when.clarification, **base)
        if title:
            return IntentPlan(
                action="create_task",
                target="task",
                parameters={"title": title, "dueAt": when.due_at, "priority": _priority(text)},
                **base,
            )

    return unsupported
