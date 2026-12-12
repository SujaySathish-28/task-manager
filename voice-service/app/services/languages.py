"""Language metadata for the voice service.

The speech recognition model (faster-whisper) detects the spoken language on its
own and reports an ISO 639-1 code.  This module normalises that code, maps it to a
human readable name, and defines the set of languages the service can explicitly
accept or force.  Auto-detection is intentionally not restricted to this set: the
model may detect any of its ~99 languages, but only codes we know a display name
for are considered *supported* for forced input and downstream text-to-speech.
"""

from __future__ import annotations

# ISO 639-1 code -> English display name.
SUPPORTED_LANGUAGES: dict[str, str] = {
    "af": "Afrikaans",
    "ar": "Arabic",
    "as": "Assamese",
    "az": "Azerbaijani",
    "bn": "Bengali",
    "ca": "Catalan",
    "cs": "Czech",
    "da": "Danish",
    "de": "German",
    "el": "Greek",
    "en": "English",
    "es": "Spanish",
    "fa": "Persian",
    "fi": "Finnish",
    "fr": "French",
    "gu": "Gujarati",
    "he": "Hebrew",
    "hi": "Hindi",
    "hu": "Hungarian",
    "id": "Indonesian",
    "it": "Italian",
    "ja": "Japanese",
    "kk": "Kazakh",
    "kn": "Kannada",
    "ko": "Korean",
    "ml": "Malayalam",
    "mr": "Marathi",
    "ms": "Malay",
    "ne": "Nepali",
    "nl": "Dutch",
    "no": "Norwegian",
    "or": "Odia",
    "pa": "Punjabi",
    "pl": "Polish",
    "pt": "Portuguese",
    "ro": "Romanian",
    "ru": "Russian",
    "si": "Sinhala",
    "sv": "Swedish",
    "sw": "Swahili",
    "ta": "Tamil",
    "te": "Telugu",
    "th": "Thai",
    "tr": "Turkish",
    "uk": "Ukrainian",
    "ur": "Urdu",
    "vi": "Vietnamese",
    "zh": "Chinese",
}

DEFAULT_LANGUAGE = "en"

# ElevenLabs Scribe returns ISO 639-3 codes (for example ``eng``), while the
# rest of the service and the browser use ISO 639-1 (``en``).
ISO_639_3_TO_1: dict[str, str] = {
    "afr": "af",
    "amh": "am",
    "ara": "ar",
    "asm": "as",
    "aze": "az",
    "ben": "bn",
    "bul": "bg",
    "cat": "ca",
    "ces": "cs",
    "cze": "cs",
    "dan": "da",
    "deu": "de",
    "ger": "de",
    "ell": "el",
    "gre": "el",
    "eng": "en",
    "fas": "fa",
    "per": "fa",
    "fin": "fi",
    "fra": "fr",
    "fre": "fr",
    "guj": "gu",
    "heb": "he",
    "hin": "hi",
    "hrv": "hr",
    "hun": "hu",
    "ind": "id",
    "ita": "it",
    "jpn": "ja",
    "kan": "kn",
    "kaz": "kk",
    "kor": "ko",
    "mal": "ml",
    "mar": "mr",
    "msa": "ms",
    "may": "ms",
    "nep": "ne",
    "nld": "nl",
    "dut": "nl",
    "nor": "no",
    "ori": "or",
    "pan": "pa",
    "pol": "pl",
    "por": "pt",
    "ron": "ro",
    "rum": "ro",
    "rus": "ru",
    "sin": "si",
    "slk": "sk",
    "slo": "sk",
    "spa": "es",
    "swa": "sw",
    "swe": "sv",
    "tam": "ta",
    "tel": "te",
    "tha": "th",
    "tur": "tr",
    "ukr": "uk",
    "urd": "ur",
    "vie": "vi",
    "zho": "zh",
    "chi": "zh",
}


def normalize_language(value: str | None) -> str | None:
    """Return a lowercase ISO 639-1 code from a raw language value.

    Handles common shapes such as ``"en"``, ``"EN"``, ``"en-US"``, ``"hi_IN"``
    and the ISO 639-3 codes returned by ElevenLabs Scribe.
    Returns ``None`` when the value is empty or unusable.
    """
    if not value or not isinstance(value, str):
        return None
    code = value.strip().lower().replace("_", "-").split("-", 1)[0]
    if not code:
        return None
    return ISO_639_3_TO_1.get(code, code)


def language_name(code: str | None) -> str:
    """Return a display name for a language code, falling back to the code itself."""
    normalized = normalize_language(code)
    if not normalized:
        return "Unknown"
    return SUPPORTED_LANGUAGES.get(normalized, normalized.upper())


def is_supported(code: str | None) -> bool:
    """Whether the code is one the service recognises for explicit overrides."""
    normalized = normalize_language(code)
    return bool(normalized) and normalized in SUPPORTED_LANGUAGES